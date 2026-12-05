#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""载异 CarOS 独立安全服务（客户端 / 本机侧）

职责
----
1. 保存并执行四档「安全防护等级」策略（low / medium / high / extreme）。
2. 校验 ZUI 应用包的厂商签名（Ed25519，密钥指纹与 OMKA 封条一致）。
3. 内置自研防病毒引擎 ZaiyiAV（zcav.py）：快速查杀走启发式，深度查杀叠加完整
   本地特征库与在线威胁情报；若系统安装了 ClamAV，则作为第二引擎一并参与。
4. 为 Shell 的安装流程提供统一闸门，并记录审计日志。

设计约束
--------
* 本文件是「独立出来的东西」：Shell 只在安装和设置里通过 JSON-RPC 调用它，
  平时不驻留、不出现在桌面。
* 信任根（厂商公钥）编译进系统目录 `security/trust/vendor.pub`，不通过 UI 修改。
* 服务端只负责签发，不参与本机放行决策；即使服务端失联，内置策略仍然生效。

命令行
------
    python3 zcsecurity.py rpc                 # Shell 使用：stdin 收 JSON，stdout 回 JSON
    python3 zcsecurity.py status [--json]
    python3 zcsecurity.py set-level high
    python3 zcsecurity.py check-install /path/app.zui --kind zui
    python3 zcsecurity.py verify /path/app.zui
    python3 zcsecurity.py scan [路径]
    python3 zcsecurity.py refresh-policy
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import zipfile
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Optional

try:  # 同目录直接运行（Host 就是这么调用的）
    import zcav
except ImportError:  # pragma: no cover - 以包方式导入
    from . import zcav

# ─────────────────────────────────────────────────────────────
# 协议常量（必须与服务端 OMKA-单向多密钥归档/server/zc_signer.py 保持一致）
# ─────────────────────────────────────────────────────────────
PACKAGE_DOMAIN = b"ZAIYI-ZUI-PACKAGE-v1\n"
POLICY_DOMAIN = b"ZAIYI-SECURITY-POLICY-v1\n"

LEVEL_ORDER = ("low", "medium", "high", "extreme")
LEVEL_ALLOW = {
    # 低：Linux 应用 + 安卓子系统 + ZUI
    "low": ["deb", "rpm", "appimage", "targz", "apk", "zui"],
    # 中：安卓子系统 + ZUI
    "medium": ["apk", "zui"],
    # 高：仅 ZUI
    "high": ["zui"],
    # 极高：仅已签名的 ZUI
    "extreme": ["zui"],
}
LEVEL_REQUIRE_SIGNATURE = {
    "low": False,
    "medium": False,
    "high": False,
    "extreme": True,
}
LEVEL_LABEL = {
    "low": {"zh": "低", "en": "Low"},
    "medium": {"zh": "中", "en": "Medium"},
    "high": {"zh": "高", "en": "High"},
    "extreme": {"zh": "极高", "en": "Extreme"},
}
KIND_LABEL = {
    "deb": {"zh": "Linux", "en": "Linux"},
    "rpm": {"zh": "Linux", "en": "Linux"},
    "appimage": {"zh": "Linux", "en": "Linux"},
    "targz": {"zh": "Linux", "en": "Linux"},
    "apk": {"zh": "安卓", "en": "Android"},
    "zui": {"zh": "ZUI", "en": "ZUI"},
}

SUPPORTED_KINDS = {"deb", "rpm", "appimage", "targz", "apk", "zui"}

# ZUI 应用包内容策略（C-01/C-02）：禁止直接触达桌面/系统内部接口。
# 逐项为 (标签, 正则)；标签会写进拒绝原因，便于测试与审计。
# 更具体的模块名放在前面，命中时能给出更准确的标签。
ZUI_FORBIDDEN_PATTERNS = (
    ("zcarplay-core", re.compile(r"\bZCarPlay\.Core\b")),
    ("zcarplay-apps", re.compile(r"\bZCarPlay\.Apps\b")),
    ("zcarplay-layers", re.compile(r"\bZCarPlay\.Layers\b")),
    ("zcarplay-views", re.compile(r"\bZCarPlay\.Views\b")),
    ("import-zcarplay", re.compile(r"\bimport\s+ZCarPlay\b")),
    ("host", re.compile(r"\bHost\s*\.")),
    ("agent", re.compile(r"\bAgent\s*\.")),
    ("security", re.compile(r"\bSecurity\s*\.")),
    ("intents", re.compile(r"\bIntents\s*\.")),
    ("qt-create-qml-object", re.compile(r"\bQt\.createQmlObject\b")),
    ("qt-include", re.compile(r"\bQt\.include\b")),
    ("xmlhttprequest", re.compile(r"\bXMLHttpRequest\b")),
    ("dynamic-import", re.compile(r"\bimport\s*\"")),
    ("pragma", re.compile(r"\bpragma\b")),
)
_ZUI_IMPORT_RE = re.compile(r"(?m)^\s*import\s+ZUI\b")
ZUI_TEXT_SUFFIXES = (".qml", ".js")
ZUI_TEXT_MAX_BYTES = 256 * 1024
ZUI_TEXT_MAX_FILES = 200


def _strip_script_comments(text: str) -> str:
    """去掉 QML/JS 注释：注释不参与执行，不应触发内容策略误报。

    只识别字符串字面量之外的注释，避免把 "http://..." 后面的代码一起吞掉。
    """
    out: list[str] = []
    quote = ""
    index = 0
    length = len(text)
    while index < length:
        char = text[index]
        nxt = text[index + 1] if index + 1 < length else ""
        if quote:
            out.append(char)
            if char == "\\" and nxt:
                out.append(nxt)
                index += 2
                continue
            if char == quote:
                quote = ""
            index += 1
            continue
        if char in ("'", '"', "`"):
            quote = char
            out.append(char)
            index += 1
            continue
        if char == "/" and nxt == "/":
            while index < length and text[index] != "\n":
                index += 1
            continue
        if char == "/" and nxt == "*":
            index += 2
            while index < length and not (text[index] == "*" and
                                          index + 1 < length and text[index + 1] == "/"):
                index += 1
            index += 2
            continue
        out.append(char)
        index += 1
    return "".join(out)


def check_qml_policy(name: str, data: Any) -> tuple[bool, str]:
    """检查单个 QML/JS 文本是否触碰禁止接口。

    返回 (ok, 标签)；命中时 ok=False 且标签为 ZUI_FORBIDDEN_PATTERNS 中的名字。
    内置 ZUI 示例包会 import ZUI，此时 Intents. 指向 ZUI 单例而非系统接口，
    因此仅在已 import ZUI 的文件中豁免该模式。
    """
    if isinstance(data, bytes):
        text = data[:ZUI_TEXT_MAX_BYTES].decode("utf-8", errors="ignore")
    else:
        text = str(data)[:ZUI_TEXT_MAX_BYTES]
    text = _strip_script_comments(text)
    zui_imported = bool(_ZUI_IMPORT_RE.search(text))
    for label, pattern in ZUI_FORBIDDEN_PATTERNS:
        if label == "intents" and zui_imported:
            continue
        if pattern.search(text):
            return False, label
    return True, ""

MESSAGES = {
    "ok": {
        "zh": "安全检查通过",
        "en": "Security check passed",
    },
    "kind-not-allowed": {
        "zh": "当前防护等级不允许安装 {kind} 应用",
        "en": "The current protection level does not allow {kind} packages",
    },
    "signature-required": {
        "zh": "当前防护等级只接受厂商签名的 ZUI 应用",
        "en": "This protection level only accepts vendor-signed ZUI packages",
    },
    "signature-invalid": {
        "zh": "应用包签名无效，文件可能已被篡改",
        "en": "Package signature is invalid; the file may have been tampered with",
    },
    "signature-missing": {
        "zh": "应用包未签名",
        "en": "Package is not signed",
    },
    "signature-unavailable": {
        "zh": "本机缺少签名校验组件",
        "en": "Signature verification is unavailable on this device",
    },
    "revoked": {
        "zh": "该应用版本已被厂商吊销",
        "en": "This app version has been revoked by the vendor",
    },
    "av-unavailable": {
        "zh": "防病毒引擎不可用，当前防护等级禁止安装",
        "en": "The antivirus engine is unavailable; installation is blocked at this level",
    },
    "av-infected": {
        "zh": "扫描到恶意内容：{threat}",
        "en": "Malware detected: {threat}",
    },
    "av-error": {
        "zh": "防病毒扫描失败，当前防护等级禁止安装",
        "en": "Antivirus scan failed; installation is blocked at this level",
    },
    "path-not-found": {
        "zh": "安装包不存在",
        "en": "Package not found",
    },
    "bad-package": {
        "zh": "不是有效的 ZUI 应用包",
        "en": "Not a valid ZUI package",
    },
    "bad-kind": {
        "zh": "无法识别的安装包类型",
        "en": "Unrecognized package type",
    },
    "tampered-archive": {
        "zh": "应用包包含非法路径，已拒绝处理",
        "en": "Package contains an unsafe path and was rejected",
    },
    "unsafe-symlink": {
        "zh": "应用包包含符号链接条目，已拒绝处理",
        "en": "Package contains a symbolic-link entry and was rejected",
    },
    "unsafe-entry": {
        "zh": "应用包包含设备/FIFO 等特殊条目，已拒绝处理",
        "en": "Package contains a device/FIFO or other special entry and was rejected",
    },
    "zui-policy-violation": {
        "zh": "ZUI 应用包包含被禁止的系统接口调用（{file}: {pattern}）",
        "en": "ZUI package uses a forbidden system interface ({file}: {pattern})",
    },
    "scan-path-denied": {
        "zh": "出于安全考虑，不允许扫描该路径",
        "en": "Scanning this path is not allowed for security reasons",
    },
    "confirm-required": {
        "zh": "修改防护等级需要显式确认",
        "en": "Changing the protection level requires explicit confirmation",
    },
    "policy-fetch-failed": {
        "zh": "无法连接策略服务器，继续使用本机策略",
        "en": "Policy server unreachable; using the local policy",
    },
    "policy-invalid": {
        "zh": "服务端策略签名无效，已忽略",
        "en": "Server policy signature is invalid and was ignored",
    },
    "policy-rollback": {
        "zh": "服务端策略版本早于本机记录，已拒绝（防回滚）",
        "en": "Server policy is older than the local record and was rejected (anti-rollback)",
    },
    "scan-clean": {
        "zh": "扫描完成，未发现威胁",
        "en": "Scan complete; no threats found",
    },
    "scan-no-targets": {
        "zh": "没有可扫描的目标",
        "en": "No scan targets",
    },
    "scan-infected": {
        "zh": "发现 {count} 个威胁",
        "en": "{count} threats found",
    },
    "scan-no-engine": {
        "zh": "未安装 ClamAV 防病毒引擎",
        "en": "ClamAV is not installed",
    },
    "scan-failed": {
        "zh": "扫描失败：{detail}",
        "en": "Scan failed: {detail}",
    },
    "bad-level": {
        "zh": "未知的防护等级",
        "en": "Unknown protection level",
    },
}


class SecurityError(Exception):
    def __init__(self, code: str, **params: Any):
        super().__init__(code)
        self.code = code
        self.params = params


def _now() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def _parse_iso(value: Any) -> Optional[datetime]:
    """解析 ISO-8601 时间；失败返回 None（策略字段校验用）。"""
    if not value:
        return None
    try:
        parsed = datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except (TypeError, ValueError):
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed


def _msg(code: str, lang: str = "zh", **params: Any) -> str:
    table = MESSAGES.get(code, {})
    text = table.get(lang) or table.get("zh") or code
    try:
        return text.format(**params)
    except (KeyError, ValueError):
        return text


def _kind_label(kind: str, lang: str) -> str:
    table = KIND_LABEL.get(kind, {})
    return table.get(lang) or table.get("zh") or kind


# ─────────────────────────────────────────────────────────────
# 路径
# ─────────────────────────────────────────────────────────────
def _home() -> Path:
    return Path(os.path.expanduser("~"))


def _probe_writable(path: Path) -> bool:
    """目录可写探测：创建目录并落一个探针文件，失败即认为不可写。"""
    try:
        path.mkdir(parents=True, exist_ok=True)
        probe = path / ".zc-write-probe"
        with open(probe, "w", encoding="utf-8") as f:
            f.write("ok")
        probe.unlink(missing_ok=True)
        return True
    except OSError:
        return False


def _resolve_dir(candidates: list[Path]) -> Path:
    """按优先级挑第一个可写目录；全不可写时退到系统临时目录。

    某些受限环境（只读用户配置、沙箱、被策略锁定的 AppData）不允许
    在 %APPDATA% / XDG_CONFIG_HOME 下建目录。以前这里会在写入时抛出
    OSError，整条 RPC 变成 "internal" 错误——表现出来就是
    「设置里改不了防护级别 / 安全服务未连接」。改为就近降级：
    能写哪个用哪个，保证服务本身可用。
    """
    for cand in candidates:
        if _probe_writable(cand):
            return cand
    fallback = Path(tempfile.gettempdir()) / "zcarplay" / "security"
    if _probe_writable(fallback):
        print("[zcsecurity] 配置目录不可写，已降级到临时目录: %s" % fallback,
              file=sys.stderr)
        return fallback
    return candidates[0]


def _config_dir() -> Path:
    override = os.environ.get("ZC_SECURITY_CONFIG_DIR")
    if override:
        return _resolve_dir([Path(override)])
    if platform.system() == "Windows":
        base = os.environ.get("APPDATA") or str(_home() / "AppData" / "Roaming")
        return _resolve_dir([Path(base) / "zcarplay" / "security",
                             _home() / ".config" / "zcarplay" / "security"])
    base = os.environ.get("XDG_CONFIG_HOME") or str(_home() / ".config")
    return _resolve_dir([Path(base) / "zcarplay" / "security"])


def _state_dir() -> Path:
    override = os.environ.get("ZC_SECURITY_STATE_DIR")
    if override:
        return _resolve_dir([Path(override)])
    if platform.system() == "Windows":
        base = os.environ.get("LOCALAPPDATA") or str(_home() / "AppData" / "Local")
        return _resolve_dir([Path(base) / "zcarplay" / "security",
                             _home() / ".local" / "state" / "zcarplay" / "security"])
    base = os.environ.get("XDG_STATE_HOME") or str(_home() / ".local" / "state")
    return _resolve_dir([Path(base) / "zcarplay" / "security"])


CONFIG_FILE = _config_dir() / "config.json"
STATE_DIR = _state_dir()
POLICY_CACHE = STATE_DIR / "policy.json"
LAST_SCAN = STATE_DIR / "last_scan.json"
AUDIT_LOG = STATE_DIR / "audit.jsonl"


_ENV_WARNED: set[str] = set()


def _env_override_allowed() -> bool:
    """安全相关环境变量只允许在开发期通过显式开关覆盖。"""
    value = str(os.environ.get("ZC_SECURITY_ALLOW_ENV_OVERRIDE") or "").strip().lower()
    return value in ("1", "true", "yes", "on")


def _env_override(name: str) -> str:
    """读取受保护的环境变量；未开启覆盖开关时忽略并只告警一次。"""
    raw = str(os.environ.get(name) or "").strip()
    if not raw:
        return ""
    if _env_override_allowed():
        return raw
    if name not in _ENV_WARNED:
        _ENV_WARNED.add(name)
        print("security: ignoring %s (set ZC_SECURITY_ALLOW_ENV_OVERRIDE=1 to override)"
              % name, file=sys.stderr)
    return ""


def _trust_file() -> Path:
    override = _env_override("ZC_SECURITY_TRUST")
    if override:
        return Path(override)
    return Path(__file__).resolve().parent / "trust" / "vendor.pub"


def _default_policy_url() -> str:
    return _env_override("ZC_SECURITY_POLICY_URL") or "https://zaiyi.dpdns.org"


# ─────────────────────────────────────────────────────────────
# 基础工具
# ─────────────────────────────────────────────────────────────
def canonical_json(payload: Any) -> bytes:
    return json.dumps(payload, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def sha256_bytes(blob: bytes) -> str:
    return hashlib.sha256(blob).hexdigest()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def _sha256_zip_entry(zf: zipfile.ZipFile, name: str) -> str:
    """流式计算 zip 条目哈希，避免把大文件整体读入内存。"""
    h = hashlib.sha256()
    with zf.open(name) as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def _read_json(path: Path, default: Any) -> Any:
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def _write_json(path: Path, payload: Any, private: bool = False) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(payload, f, ensure_ascii=False, indent=2, sort_keys=True)
        f.write("\n")
    os.replace(tmp, path)
    if private:
        try:
            os.chmod(path, 0o600)
        except OSError:
            pass


# ─────────────────────────────────────────────────────────────
# Ed25519 校验（优先 cryptography，缺少时退回纯 Python 实现）
# ─────────────────────────────────────────────────────────────
try:  # pragma: no cover - 取决于运行环境
    from cryptography.exceptions import InvalidSignature
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

    _HAVE_CRYPTO = True
except Exception:  # noqa: BLE001
    _HAVE_CRYPTO = False

if os.environ.get("ZC_SECURITY_PURE_PY"):
    # 便于在无 cryptography 的镜像上验证回退实现
    _HAVE_CRYPTO = False

_P = 2 ** 255 - 19
_L = 2 ** 252 + 27742317777372353535851937790883648493
_D = (-121665 * pow(121666, _P - 2, _P)) % _P
_I = pow(2, (_P - 1) // 4, _P)


def _ed_inv(x: int) -> int:
    return pow(x, _P - 2, _P)


def _ed_decompress(blob: bytes) -> Optional[tuple[int, int]]:
    if len(blob) != 32:
        return None
    y = int.from_bytes(blob, "little") & ((1 << 255) - 1)
    if y >= _P:  # 非规范编码，直接拒绝
        return None
    sign = blob[31] >> 7
    x2 = (y * y - 1) * _ed_inv(_D * y * y + 1) % _P
    x = pow(x2, (_P + 3) // 8, _P)
    if (x * x - x2) % _P:
        x = x * _I % _P
    if (x * x - x2) % _P:
        return None
    if (x & 1) != sign:
        x = _P - x
    return (x, y)


def _ed_add(p: tuple[int, int], q: tuple[int, int]) -> tuple[int, int]:
    x1, y1 = p
    x2, y2 = q
    den = _D * x1 * x2 * y1 * y2 % _P
    x3 = (x1 * y2 + x2 * y1) * _ed_inv(1 + den) % _P
    y3 = (y1 * y2 + x1 * x2) * _ed_inv(1 - den) % _P
    return (x3, y3)


def _ed_mul(point: tuple[int, int], scalar: int) -> tuple[int, int]:
    result = (0, 1)
    addend = point
    while scalar:
        if scalar & 1:
            result = _ed_add(result, addend)
        addend = _ed_add(addend, addend)
        scalar >>= 1
    return result


_BY = 4 * _ed_inv(5) % _P
_BY_BYTES = bytearray(_BY.to_bytes(32, "little"))
_BY_BYTES[31] &= 0x7F
_BASE_POINT = _ed_decompress(bytes(_BY_BYTES))
if _BASE_POINT is None:  # pragma: no cover - 理论上不会发生
    raise RuntimeError("Ed25519 基点初始化失败")
_BASE = _BASE_POINT


def _ed_verify_py(public: bytes, signature: bytes, message: bytes) -> bool:
    if len(public) != 32 or len(signature) != 64:
        return False
    a_point = _ed_decompress(public)
    r_point = _ed_decompress(signature[:32])
    if a_point is None or r_point is None:
        return False
    # 拒绝小阶公钥 / R 点（8 个小阶点等价于 [8]P 为无穷远）。
    if _ed_mul(a_point, 8) == (0, 1) or _ed_mul(r_point, 8) == (0, 1):
        return False
    s = int.from_bytes(signature[32:], "little")
    if s >= _L:
        return False
    h = int.from_bytes(hashlib.sha512(signature[:32] + public + message).digest(), "little") % _L
    return _ed_mul(_BASE, s) == _ed_add(r_point, _ed_mul(a_point, h))


def ed25519_verify(public_raw: bytes, signature: bytes, message: bytes) -> bool:
    if _HAVE_CRYPTO:
        try:
            Ed25519PublicKey.from_public_bytes(public_raw).verify(signature, message)
            return True
        except InvalidSignature:
            return False
        except Exception:  # noqa: BLE001
            return False
    return _ed_verify_py(public_raw, signature, message)


def fingerprint_of(raw_public: bytes) -> str:
    return hashlib.sha256(raw_public).hexdigest()


def load_trust_key() -> Optional[bytes]:
    path = _trust_file()
    try:
        text = path.read_text(encoding="utf-8")
    except OSError:
        return None
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("{"):
            try:
                obj = json.loads(line)
                line = str(obj.get("public_key") or obj.get("pub") or "")
            except ValueError:
                continue
        line = line.strip()
        try:
            if len(line) == 64:
                return bytes.fromhex(line)
            return base64.b64decode(line, validate=True)
        except (ValueError, TypeError):
            continue
    return None


# ─────────────────────────────────────────────────────────────
# 配置与策略
# ─────────────────────────────────────────────────────────────
DEFAULT_CONFIG = {
    "level": "medium",
    "av_enabled": True,
    "policy_url": "",  # 空 = 使用 ZC_SECURITY_POLICY_URL / 本机默认
}


def load_config() -> dict:
    cfg = dict(DEFAULT_CONFIG)
    stored = _read_json(CONFIG_FILE, {})
    if isinstance(stored, dict):
        cfg.update({k: v for k, v in stored.items() if k in DEFAULT_CONFIG})
    if cfg.get("level") not in LEVEL_ORDER:
        cfg["level"] = "medium"
    cfg["av_enabled"] = bool(cfg.get("av_enabled", True))
    return cfg


def save_config(cfg: dict) -> None:
    _write_json(CONFIG_FILE, cfg)


def builtin_policy() -> dict:
    return {
        "schema": 1,
        "product": "Zaiyi CarOS",
        "issued_at": _now(),
        "expires_at": None,
        "levels": {
            key: {
                "allow": list(LEVEL_ALLOW[key]),
                "require_signature": LEVEL_REQUIRE_SIGNATURE[key],
            }
            for key in LEVEL_ORDER
        },
        "av": {"required": True, "fail_closed": ["high", "extreme"]},
        "revoked": [],
    }


def _verify_policy_envelope(envelope: Any, allow_expired: bool = False) -> Optional[dict]:
    if not isinstance(envelope, dict):
        return None
    payload = envelope.get("payload")
    if not isinstance(payload, dict):
        return None
    key = load_trust_key()
    if key is None:
        return None
    if envelope.get("key_id") != fingerprint_of(key):
        return None
    try:
        sig = base64.b64decode(envelope.get("sig", ""), validate=True)
    except (ValueError, TypeError):
        return None
    if not ed25519_verify(key, sig, POLICY_DOMAIN + canonical_json(payload)):
        return None
    if payload.get("schema") != 1 or not isinstance(payload.get("levels"), dict):
        return None
    # issued_at 必填：既用于展示，也用于防回滚比较
    if _parse_iso(payload.get("issued_at")) is None:
        return None
    revoked = payload.get("revoked")
    if revoked is not None and not isinstance(revoked, list):
        return None
    for level_cfg in payload["levels"].values():
        if not isinstance(level_cfg, dict):
            return None
        allow = level_cfg.get("allow")
        if allow is not None and not isinstance(allow, list):
            return None
    expires = payload.get("expires_at")
    if expires and not allow_expired:
        try:
            if datetime.fromisoformat(str(expires).replace("Z", "+00:00")) < datetime.now(timezone.utc):
                return None
        except ValueError:
            return None
    return payload


def current_policy() -> tuple[dict, str]:
    # 过期但签名有效的缓存仍然使用：吊销清单不能因为策略过期而丢失。
    # 新鲜度由 status() 的 policy_expired 字段单独呈现。
    cached = _read_json(POLICY_CACHE, None)
    payload = _verify_policy_envelope(cached, allow_expired=True)
    if payload is not None:
        return payload, "signed"
    return builtin_policy(), "builtin"


def _policy_rollback(payload: dict) -> bool:
    """防回滚：新策略的 issued_at 不得早于本机已接受的策略（等值允许）。"""
    new_ts = _parse_iso(payload.get("issued_at"))
    cached = _verify_policy_envelope(_read_json(POLICY_CACHE, None), allow_expired=True)
    old_ts = _parse_iso((cached or {}).get("issued_at"))
    return bool(new_ts and old_ts and new_ts < old_ts)


def _policy_url(cfg: dict) -> str:
    return str(cfg.get("policy_url") or "").strip() or _default_policy_url()


def refresh_policy(lang: str = "zh") -> dict:
    cfg = load_config()
    url = _policy_url(cfg).rstrip("/") + "/v1/policy"
    try:
        req = urllib.request.Request(url, headers={"Accept": "application/json"})
        with urllib.request.urlopen(req, timeout=6) as resp:
            envelope = json.loads(resp.read().decode("utf-8"))
    except (urllib.error.URLError, OSError, ValueError) as exc:
        return {
            "ok": False,
            "code": "policy-fetch-failed",
            "message": _msg("policy-fetch-failed", lang),
            "detail": str(exc),
            "policy_source": current_policy()[1],
        }
    payload = _verify_policy_envelope(envelope)
    if payload is None:
        return {
            "ok": False,
            "code": "policy-invalid",
            "message": _msg("policy-invalid", lang),
            "policy_source": current_policy()[1],
        }
    if _policy_rollback(payload):
        return {
            "ok": False,
            "code": "policy-rollback",
            "message": _msg("policy-rollback", lang),
            "policy_source": current_policy()[1],
            "issued_at": payload.get("issued_at"),
        }
    _write_json(POLICY_CACHE, envelope, private=True)
    return {
        "ok": True,
        "message": "策略已更新" if lang == "zh" else "Policy updated",
        "policy_source": "signed",
        "issued_at": payload.get("issued_at"),
        "expires_at": payload.get("expires_at"),
        "revoked": len(payload.get("revoked") or []),
    }


# ─────────────────────────────────────────────────────────────
# ClamAV 防病毒
# ─────────────────────────────────────────────────────────────
def _find_av() -> tuple[Optional[str], Optional[str]]:
    for name in ("clamdscan", "clamscan"):
        path = shutil.which(name)
        if path:
            return name, path
    for candidate in ("/usr/bin/clamdscan", "/usr/local/bin/clamdscan",
                      "/usr/bin/clamscan", "/usr/local/bin/clamscan"):
        if os.path.exists(candidate):
            return os.path.basename(candidate), candidate
    return None, None


def av_status() -> dict:
    """内置 ZaiyiAV 永远可用；ClamAV 存在时作为第二引擎叠加。"""
    builtin = zcav.engine_status()
    base = {
        "engine": builtin["engine"],
        "available": True,
        "version": builtin["version"],
        "database": builtin["database_version"],
        "daemon": False,
        "detail": "builtin",
        "builtin": True,
        "signatures": builtin["signatures"],
        "rules": builtin["rules"],
        "updated_at": builtin["database_updated_at"],
        "online": builtin["online"],
        "sources": builtin["sources"],
        "clamav_available": False,
    }
    name, path = _find_av()
    if not name or not path:
        return base
    version = ""
    database = ""
    try:
        proc = subprocess.run([path, "--version"], capture_output=True, text=True, timeout=6)
        line = (proc.stdout or proc.stderr or "").strip().splitlines()
        if line:
            version = line[0].strip()
            # 典型输出：ClamAV 1.4.2/27461/Thu Nov 20 08:12:31 2025
            parts = version.split()
            if len(parts) >= 2 and "/" in parts[1]:
                db = parts[1].split("/")
                if len(db) >= 2:
                    database = db[1]
    except (OSError, subprocess.SubprocessError):
        pass
    base.update({
        "engine": "ClamAV + ZaiyiAV",
        "version": version or base["version"],
        "database": database or base["database"],
        "daemon": name == "clamdscan",
        "detail": "ok",
        "clamav_available": True,
        "clamav": {"name": name, "path": path, "version": version, "database": database},
    })
    return base


def av_scan(target: Path) -> dict:
    name, path = _find_av()
    if not name or not path:
        return {"ok": False, "code": "scan-no-engine", "threats": []}
    cmd = [path, "--no-summary", "--stdout", "--infected"]
    if name == "clamscan":
        cmd.append("-r")
    cmd.append(str(target))
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=300)
    except subprocess.TimeoutExpired:
        return {"ok": False, "code": "scan-failed", "detail": "timeout", "threats": []}
    except (OSError, subprocess.SubprocessError) as exc:
        return {"ok": False, "code": "scan-failed", "detail": str(exc), "threats": []}
    output = (proc.stdout or "") + (proc.stderr or "")
    threats: list[dict] = []
    for line in output.splitlines():
        if "FOUND" not in line:
            continue
        left = line.rsplit("FOUND", 1)[0].rstrip()
        if ": " in left:
            file_part, threat = left.rsplit(": ", 1)
            threats.append({"file": file_part.strip(), "threat": threat.strip()})
        else:
            threats.append({"file": "", "threat": left.strip()})
    if proc.returncode in (0, 1):
        return {
            "ok": True,
            "clean": proc.returncode == 0 and not threats,
            "threats": threats,
            "engine": name,
        }
    return {"ok": False, "code": "scan-failed", "detail": f"exit={proc.returncode}", "threats": threats}


def _engine_scan(target: Path, mode: str = "quick", lang: str = "zh", online: bool = True) -> dict:
    """内置 ZaiyiAV 的统一调用点；异常也折算成扫描结果。"""
    try:
        return zcav.scan_paths([str(target)], mode=mode, lang=lang, online=online, record=False)
    except Exception as exc:  # noqa: BLE001 - 引擎异常不应击穿安全服务
        return {"ok": False, "code": "scan-failed", "detail": str(exc), "threats": []}


def _merge_threats(*groups) -> list[dict]:
    """多引擎结果按（文件, 威胁名）去重，保留首个来源。"""
    out: list[dict] = []
    seen = set()
    for group in groups:
        for item in group or []:
            key = (str(item.get("file") or ""), str(item.get("threat") or ""))
            if key in seen:
                continue
            seen.add(key)
            out.append(item)
    return out


# ─────────────────────────────────────────────────────────────
# ZUI 包签名 / 完整性校验
# ─────────────────────────────────────────────────────────────
def _safe_zip_names(zf: zipfile.ZipFile) -> list[str]:
    names: list[str] = []
    seen = set()
    for info in zf.infolist():
        # external_attr 高 16 位是 Unix 模式；符号链接和特殊条目直接拒绝。
        mode = (info.external_attr >> 16) & 0o170000
        if mode == 0o120000:
            raise SecurityError("unsafe-symlink")
        if mode not in (0, 0o040000, 0o100000):
            raise SecurityError("unsafe-entry")
        if info.is_dir():
            continue
        name = info.filename
        if not name:  # 空名条目
            raise SecurityError("unsafe-entry")
        if "\\" in name:  # 统一用 /，避免同一条目出现两种写法
            raise SecurityError("tampered-archive")
        if name.startswith("/") or (len(name) > 1 and name[1] == ":"):
            raise SecurityError("tampered-archive")
        if any(part == ".." for part in name.split("/")):
            raise SecurityError("tampered-archive")
        if name in seen:  # 重名条目（zip confusable）一律拒绝
            raise SecurityError("tampered-archive")
        seen.add(name)
        names.append(name)
    return names


def analyze_package(path: Path) -> dict:
    if not path.exists() or not path.is_file():
        raise SecurityError("path-not-found")
    try:
        package_sha = sha256_file(path)
    except OSError:
        raise SecurityError("path-not-found")
    result: dict[str, Any] = {
        "path": str(path),
        "package_sha256": package_sha,
        "signature_state": "absent",
        "signed": False,
        "id": "",
        "name": path.stem,
        "version": "",
        "key_id": "",
        "files_checked": 0,
    }
    try:
        with zipfile.ZipFile(path) as zf:
            names = _safe_zip_names(zf)
            if "manifest.json" not in names:
                raise SecurityError("bad-package")
            manifest_bytes = zf.read("manifest.json")
            if len(manifest_bytes) > 1024 * 1024:
                raise SecurityError("bad-package")
            try:
                manifest = json.loads(manifest_bytes.decode("utf-8"))
            except (UnicodeDecodeError, ValueError):
                raise SecurityError("bad-package")
            if not isinstance(manifest, dict):
                raise SecurityError("bad-package")
            result["id"] = str(manifest.get("id") or "")
            result["name"] = str(manifest.get("name") or result["name"])
            result["version"] = str(manifest.get("version") or "")

            # 内容策略：只扫描 .qml/.js 文本，并限制单文件与条目数量防 DoS。
            text_files = [n for n in names if n.lower().endswith(ZUI_TEXT_SUFFIXES)]
            for name in text_files[:ZUI_TEXT_MAX_FILES]:
                try:
                    with zf.open(name) as handle:
                        raw = handle.read(ZUI_TEXT_MAX_BYTES + 1)
                except (KeyError, OSError, zipfile.BadZipFile):
                    continue
                ok, label = check_qml_policy(name, raw)
                if not ok:
                    raise SecurityError("zui-policy-violation", file=name, pattern=label)

            if "manifest.sig" not in names:
                return result

            try:
                sig_raw = zf.read("manifest.sig")
                if len(sig_raw) > 64 * 1024:
                    result["signature_state"] = "invalid"
                    return result
                sig_doc = json.loads(sig_raw.decode("utf-8"))
            except (UnicodeDecodeError, ValueError):
                result["signature_state"] = "invalid"
                return result
            if not isinstance(sig_doc, dict) or sig_doc.get("alg") != "Ed25519":
                result["signature_state"] = "invalid"
                return result
            key = load_trust_key()
            if key is None:
                result["signature_state"] = "untrusted"
                return result
            key_id = fingerprint_of(key)
            if sig_doc.get("key_id") != key_id:
                result["signature_state"] = "invalid"
                return result
            try:
                sig = base64.b64decode(sig_doc.get("sig", ""), validate=True)
            except (ValueError, TypeError):
                result["signature_state"] = "invalid"
                return result
            if not ed25519_verify(key, sig, PACKAGE_DOMAIN + manifest_bytes):
                result["signature_state"] = "invalid"
                return result

            declared = manifest.get("files")
            if not isinstance(declared, dict):
                result["signature_state"] = "invalid"
                return result
            actual_names = [n for n in names if n not in ("manifest.json", "manifest.sig")]
            if set(actual_names) != set(declared.keys()):
                result["signature_state"] = "invalid"
                return result
            for name in actual_names:
                digest = _sha256_zip_entry(zf, name)
                if digest != str(declared.get(name) or "").lower():
                    result["signature_state"] = "invalid"
                    return result
            result["signature_state"] = "valid"
            result["signed"] = True
            result["key_id"] = key_id
            result["files_checked"] = len(actual_names)
            return result
    except zipfile.BadZipFile:
        raise SecurityError("bad-package")
    except OSError:
        raise SecurityError("path-not-found")


def normalize_kind(kind: str, path: Path) -> str:
    kind = (kind or "").strip().lower()
    if kind:
        return kind
    name = path.name.lower()
    if name.endswith((".tar.gz", ".tgz")):
        return "targz"
    for ext, k in ((".deb", "deb"), (".rpm", "rpm"), (".appimage", "appimage"),
                   (".zip", "zui"), (".apk", "apk")):
        if name.endswith(ext):
            return k
    return ""


def _revoked_match(info: dict, policy: dict) -> Optional[dict]:
    for item in policy.get("revoked") or []:
        if not isinstance(item, dict):
            continue
        revoked_sha = str(item.get("sha256") or "").lower()
        if revoked_sha and revoked_sha == str(info.get("package_sha256") or "").lower():
            return item
        if item.get("app_id") and item.get("app_id") == info.get("id"):
            version = item.get("version", "*")
            if version in ("*", "", None) or version == info.get("version"):
                return item
    return None


def _audit_hash(record: dict) -> str:
    """对记录内容（含 prev）计算 sha256；hash 字段本身不参与计算。"""
    body = {k: v for k, v in record.items() if k != "hash"}
    return hashlib.sha256(canonical_json(body)).hexdigest()


def _audit_last_hash(path: Optional[Path] = None) -> str:
    """读取最后一条带 hash 的记录；旧格式或空文件返回空串。"""
    target = path or AUDIT_LOG
    try:
        with open(target, "rb") as f:
            f.seek(0, os.SEEK_END)
            size = f.tell()
            if size <= 0:
                return ""
            f.seek(max(0, size - 65536))
            lines = f.read().splitlines()
    except OSError:
        return ""
    for line in reversed(lines):
        try:
            record = json.loads(line.decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            continue
        value = str(record.get("hash") or "")
        if value:
            return value
    return ""


def _audit(entry: dict) -> None:
    try:
        STATE_DIR.mkdir(parents=True, exist_ok=True)
        payload = {"ts": _now(), **entry}
        payload["prev"] = _audit_last_hash()
        payload["hash"] = _audit_hash(payload)
        with open(AUDIT_LOG, "a", encoding="utf-8") as f:
            f.write(json.dumps(payload, ensure_ascii=False, sort_keys=True) + "\n")
        try:
            os.chmod(AUDIT_LOG, 0o600)
        except OSError:
            pass
    except OSError:
        pass


def verify_audit_chain(path: Optional[Path] = None) -> dict:
    """校验审计日志哈希链；旧条目（无 hash）跳过但仍计入。"""
    target = path or AUDIT_LOG
    try:
        lines = target.read_text(encoding="utf-8").splitlines()
    except OSError:
        return {"ok": True, "entries": 0, "hashed": 0, "legacy": 0, "broken_at": None}
    prev = ""
    hashed = 0
    legacy = 0
    for index, line in enumerate(lines):
        if not line.strip():
            continue
        try:
            record = json.loads(line)
        except ValueError:
            return {"ok": False, "entries": len(lines), "hashed": hashed,
                    "legacy": legacy, "broken_at": index}
        if "hash" not in record:
            legacy += 1
            continue
        if str(record.get("prev") or "") != prev or record.get("hash") != _audit_hash(record):
            return {"ok": False, "entries": len(lines), "hashed": hashed,
                    "legacy": legacy, "broken_at": index}
        prev = str(record["hash"])
        hashed += 1
    return {"ok": True, "entries": len(lines), "hashed": hashed,
            "legacy": legacy, "broken_at": None}


def _level_config(level: str, policy: dict) -> tuple[str, dict]:
    if level not in LEVEL_ORDER:
        raise SecurityError("bad-level")
    levels = policy.get("levels") or {}
    lv = levels.get(level)
    if not isinstance(lv, dict):
        lv = {"allow": LEVEL_ALLOW[level], "require_signature": LEVEL_REQUIRE_SIGNATURE[level]}
    allow = [str(x) for x in (lv.get("allow") or [])]
    require_sig = bool(lv.get("require_signature"))
    return level, {"allow": allow, "require_signature": require_sig}


def policy_check_package(path: Path, kind: str, level: str, lang: str = "zh") -> dict:
    policy, source = current_policy()
    # H-02：请求体里的 level 不可覆盖本机策略，一律以已保存配置为准。
    level, lv = _level_config(load_config()["level"], policy)
    kind = normalize_kind(kind, path)
    if kind not in SUPPORTED_KINDS:
        return {
            "ok": False,
            "code": "bad-kind",
            "message": _msg("bad-kind", lang),
            "level": level,
            "policy_source": source,
        }
    if kind not in lv["allow"]:
        return {
            "ok": False,
            "code": "kind-not-allowed",
            "message": _msg("kind-not-allowed", lang, kind=_kind_label(kind, lang)),
            "kind": kind,
            "level": level,
            "policy_source": source,
        }

    info: dict = {"path": str(path), "package_sha256": "", "signature_state": "absent",
                  "signed": False, "id": "", "version": "", "name": path.stem}
    if kind == "zui":
        try:
            info = analyze_package(path)
        except SecurityError as exc:
            return {
                "ok": False,
                "code": exc.code,
                "message": _msg(exc.code, lang, **exc.params),
                "kind": kind,
                "level": level,
                "policy_source": source,
            }
        if info["signature_state"] in ("invalid", "untrusted"):
            return {
                "ok": False,
                "code": "signature-invalid",
                "message": _msg("signature-invalid", lang),
                "kind": kind,
                "level": level,
                "signature": info["signature_state"],
                "package": info,
                "policy_source": source,
            }
        if lv["require_signature"] and info["signature_state"] != "valid":
            return {
                "ok": False,
                "code": "signature-required",
                "message": _msg("signature-required", lang),
                "kind": kind,
                "level": level,
                "signature": info["signature_state"],
                "package": info,
                "policy_source": source,
            }

    # 非 zui 包也要算哈希：吊销清单按 sha256 拉黑时对所有格式生效
    if not info.get("package_sha256"):
        try:
            info["package_sha256"] = sha256_file(path)
        except OSError:
            return {
                "ok": False,
                "code": "path-not-found",
                "message": _msg("path-not-found", lang),
                "kind": kind,
                "level": level,
                "policy_source": source,
            }

    revoked = _revoked_match(info, policy)
    if revoked is not None:
        return {
            "ok": False,
            "code": "revoked",
            "message": _msg("revoked", lang),
            "kind": kind,
            "level": level,
            "revoked": revoked,
            "package": info,
            "policy_source": source,
        }

    return {
        "ok": True,
        "message": _msg("ok", lang),
        "kind": kind,
        "level": level,
        "signature": info.get("signature_state", "absent"),
        "package": info,
        "policy_source": source,
    }


def check_install(path_str: str, kind: str, level: str, lang: str = "zh") -> dict:
    path = Path(path_str)
    cfg = load_config()
    policy, source = current_policy()
    # H-02：忽略调用方传入的 level，防护等级只来自本机配置。
    level, lv = _level_config(cfg["level"], policy)
    base = policy_check_package(path, kind, level, lang)
    if not base.get("ok"):
        _audit({
            "action": "install",
            "decision": "blocked",
            "code": base.get("code"),
            "path": path_str,
            "kind": base.get("kind", kind),
            "level": level,
            "signature": base.get("signature"),
            "policy_source": source,
        })
        return base

    av_required = bool((policy.get("av") or {}).get("required", True))
    fail_closed = set((policy.get("av") or {}).get("fail_closed") or ["high", "extreme"])
    warning = ""

    # H-01：安装门禁始终按策略执行扫描；av_enabled 只影响手动扫描/UI 状态。
    if av_required:
        status = av_status()
        builtin_scan = _engine_scan(path, "quick", lang, online=False)
        clam_scan = av_scan(path) if status.get("clamav_available") else None
        threats = _merge_threats(builtin_scan.get("threats"),
                                (clam_scan or {}).get("threats") if clam_scan else None)
        failures = []
        if not builtin_scan.get("ok"):
            failures.append(str(builtin_scan.get("detail") or builtin_scan.get("code") or "builtin"))
        if clam_scan is not None and not clam_scan.get("ok"):
            failures.append(str(clam_scan.get("detail") or clam_scan.get("code") or "clamav"))

        if threats:
            threat = "; ".join(str(t.get("threat", "")) for t in threats) or "Malware"
            result = {
                "ok": False,
                "code": "av-infected",
                "message": _msg("av-infected", lang, threat=threat),
                "kind": base["kind"],
                "level": level,
                "signature": base["signature"],
                "av": status,
                "scan": {"clean": False, "threats": threats,
                         "engine": status.get("engine"), "mode": "quick"},
                "policy_source": source,
            }
            _audit({
                "action": "install",
                "decision": "blocked",
                "code": "av-infected",
                "path": path_str,
                "kind": base["kind"],
                "level": level,
                "signature": base["signature"],
                "threats": threats,
            })
            return result
        if failures and level in fail_closed:
            result = {
                "ok": False,
                "code": "av-error",
                "message": _msg("av-error", lang),
                "kind": base["kind"],
                "level": level,
                "signature": base["signature"],
                "av": status,
                "detail": failures,
                "policy_source": source,
            }
            _audit({
                "action": "install",
                "decision": "blocked",
                "code": "av-error",
                "path": path_str,
                "kind": base["kind"],
                "level": level,
                "signature": base["signature"],
            })
            return result
        if failures:
            warning = _msg("scan-failed", lang, detail="; ".join(failures))
        else:
            base["scan"] = {"clean": True, "threats": [], "mode": "quick",
                            "engine": status.get("engine")}
            base["av"] = status
    else:
        warning = "该防护等级不要求防病毒扫描" if lang == "zh" \
            else "Antivirus scanning is not required at this level"

    base["warning"] = warning
    base["av_required"] = av_required
    _audit({
        "action": "install",
        "decision": "allowed",
        "path": path_str,
        "kind": base.get("kind"),
        "level": level,
        "signature": base.get("signature"),
        "av": (base.get("av") or {}).get("engine"),
        "policy_source": source,
    })
    return base


# ─────────────────────────────────────────────────────────────
# 状态 / 扫描 / 审计
# ─────────────────────────────────────────────────────────────
def _public_levels(policy: dict) -> list[dict]:
    out = []
    for key in LEVEL_ORDER:
        lv = (policy.get("levels") or {}).get(key) or {}
        out.append({
            "key": key,
            "label": LEVEL_LABEL[key],
            "allow": list(lv.get("allow") or LEVEL_ALLOW[key]),
            "require_signature": bool(lv.get("require_signature", LEVEL_REQUIRE_SIGNATURE[key])),
        })
    return out


def status(lang: str = "zh") -> dict:
    cfg = load_config()
    policy, source = current_policy()
    key = load_trust_key()
    cached = _read_json(POLICY_CACHE, None)
    verified_payload = _verify_policy_envelope(cached, allow_expired=True)
    expires = (verified_payload or {}).get("expires_at")
    expired = False
    if expires:
        try:
            expired = datetime.fromisoformat(str(expires).replace("Z", "+00:00")) < datetime.now(timezone.utc)
        except ValueError:
            expired = True
    return {
        "ok": True,
        "level": cfg["level"],
        "level_label": LEVEL_LABEL[cfg["level"]],
        "levels": _public_levels(policy),
        "policy_source": source,
        "policy_verified": source == "signed",
        "policy_expires_at": expires,
        "policy_expired": expired,
        "revoked": len(policy.get("revoked") or []),
        "av_enabled": cfg["av_enabled"],
        "av": av_status(),
        "trust": {
            "present": key is not None,
            "key_id": fingerprint_of(key) if key else "",
            "file": str(_trust_file()),
        },
        "last_scan": _read_json(LAST_SCAN, {}),
        "policy_url": _policy_url(cfg),
        "lang": lang,
        "time": _now(),
    }


def scan_targets(target: Optional[str]) -> list[Path]:
    if target:
        return [Path(target)]
    # 未指定路径时扫描应用数据目录（GUI 的「快速/深度查杀」就是这样调用的）
    return [Path(p) for p in zcav.default_targets()]


def perform_scan(target: Optional[str], lang: str = "zh",
                 mode: str = "quick", online: bool = True) -> dict:
    """快速查杀 = 内置启发式；深度查杀 = 完整本地库 + 联网情报（+ ClamAV）。"""
    mode = "deep" if str(mode).lower() == "deep" else "quick"
    # L-04：用户指定路径必须落在白名单扫描根内，避免被拿来扫系统目录。
    if target and not zcav.is_allowed_scan_target(target):
        declined = {
            "ok": False,
            "clean": False,
            "code": "scan-path-denied",
            "mode": mode,
            "threats": [],
            "threat_count": 0,
            "scanned": 0,
            "scanned_files": 0,
            "scanned_bytes": 0,
            "duration_ms": 0,
            "targets": [str(target)],
            "engine": av_status().get("engine"),
            "message": _msg("scan-path-denied", lang),
            "time": _now(),
        }
        _audit({"action": "scan", "decision": "denied",
                "code": "scan-path-denied", "targets": [str(target)]})
        return declined
    targets = scan_targets(target)
    status_av = av_status()
    if not targets:
        return {
            "ok": True,
            "clean": True,
            "mode": mode,
            "threats": [],
            "scanned": 0,
            "scanned_files": 0,
            "scanned_bytes": 0,
            "duration_ms": 0,
            "targets": [],
            "engine": status_av.get("engine"),
            "av": status_av,
            "database": zcav.engine_status(),
            "online": {"enabled": bool(online and mode == "deep")},
            "message": _msg("scan-no-targets", lang),
            "time": _now(),
        }

    # 先不写历史：ClamAV 合并后的完整威胁列表需要写进历史，否则历史威胁数偏少。
    result = zcav.scan_paths([str(t) for t in targets], mode=mode, lang=lang, online=online, record=False)
    threats = list(result.get("threats") or [])
    engines = [str(result.get("engine") or "ZaiyiAV")]
    if mode == "deep" and status_av.get("clamav_available"):
        clam_threats: list[dict] = []
        for item in targets:
            clam = av_scan(item)
            if clam.get("ok"):
                clam_threats.extend(clam.get("threats") or [])
        threats = _merge_threats(threats, clam_threats)
        engines.append("ClamAV")

    clean = not threats
    message = (_msg("scan-infected", lang, count=len(threats)) if threats
               else _msg("scan-clean", lang))
    out = {
        "ok": bool(result.get("ok", True)),
        "clean": clean,
        "mode": mode,
        "threats": threats,
        "threat_count": len(threats),
        "scanned": int(result.get("scanned_files") or 0),
        "scanned_files": int(result.get("scanned_files") or 0),
        "scanned_bytes": int(result.get("scanned_bytes") or 0),
        "duration_ms": int(result.get("duration_ms") or 0),
        "targets": list(result.get("targets") or [str(t) for t in targets]),
        "truncated": bool(result.get("truncated")),
        "engine": status_av.get("engine"),
        "engines": engines,
        "av": status_av,
        "database": result.get("database") or {},
        "online": result.get("online") or {},
        "message": message,
        "time": result.get("time") or _now(),
    }
    _write_json(LAST_SCAN, {
        "time": out["time"],
        "clean": clean,
        "mode": mode,
        "threats": threats[:50],
        "threat_count": len(threats),
        "scanned": out["scanned"],
        "scanned_files": out["scanned_files"],
        "scanned_bytes": out["scanned_bytes"],
        "duration_ms": out["duration_ms"],
        "targets": out["targets"][:3],
        "engines": engines,
        "database": out["database"],
        "online": out["online"],
        "message": message,
    })
    zcav.record_history(out)
    _audit({"action": "scan", "decision": "clean" if clean else "threat",
            "mode": mode, "targets": out["targets"], "threats": threats[:50]})
    return out


def recent_audit(limit: int = 8) -> list[dict]:
    try:
        lines = AUDIT_LOG.read_text(encoding="utf-8").splitlines()
    except OSError:
        return []
    out: list[dict] = []
    for line in reversed(lines[-max(1, limit * 4):]):
        try:
            out.append(json.loads(line))
        except ValueError:
            continue
        if len(out) >= limit:
            break
    return out


# ─────────────────────────────────────────────────────────────
# RPC / CLI
# ─────────────────────────────────────────────────────────────
def dispatch(req: dict) -> dict:
    action = str(req.get("action") or "status")
    lang = str(req.get("lang") or "zh")
    if lang not in ("zh", "en"):
        lang = "zh"

    if action == "status":
        return status(lang)
    if action == "levels":
        policy, source = current_policy()
        return {"ok": True, "levels": _public_levels(policy), "policy_source": source}
    if action == "setLevel":
        level = str(req.get("level") or "")
        if level not in LEVEL_ORDER:
            return {"ok": False, "code": "bad-level", "message": _msg("bad-level", lang)}
        if req.get("confirm") is not True:
            return {"ok": False, "code": "confirm-required",
                    "message": _msg("confirm-required", lang)}
        cfg = load_config()
        old = cfg["level"]
        cfg["level"] = level
        try:
            save_config(cfg)
        except OSError as exc:
            return {"ok": False, "code": "config-unwritable",
                    "message": ("无法保存防护级别：配置目录不可写（%s）" % exc
                                if lang == "zh"
                                else "Cannot save protection level: "
                                     "config directory is not writable (%s)" % exc)}
        downgrade = LEVEL_ORDER.index(level) < LEVEL_ORDER.index(old)
        _audit({"action": "level-change", "from": old, "to": level,
                "downgrade": downgrade, "confirmed": True})
        label = LEVEL_LABEL[level][lang]
        message = ("防护级别已调整为「%s」" % label) if lang == "zh" \
            else ("Protection level set to %s" % label)
        return {"ok": True, "level": level, "previous": old,
                "label": LEVEL_LABEL[level], "message": message}
    if action == "setAvEnabled":
        cfg = load_config()
        cfg["av_enabled"] = bool(req.get("enabled", True))
        try:
            save_config(cfg)
        except OSError as exc:
            return {"ok": False, "code": "config-unwritable",
                    "message": ("无法保存设置：配置目录不可写（%s）" % exc
                                if lang == "zh"
                                else "Cannot save setting: "
                                     "config directory is not writable (%s)" % exc)}
        return {"ok": True, "av_enabled": cfg["av_enabled"]}
    if action == "policyCheck":
        return policy_check_package(Path(str(req.get("path") or "")),
                                    str(req.get("kind") or ""),
                                    str(req.get("level") or load_config()["level"]),
                                    lang)
    if action == "checkInstall":
        return check_install(str(req.get("path") or ""),
                             str(req.get("kind") or ""),
                             str(req.get("level") or load_config()["level"]),
                             lang)
    if action == "verify":
        path = Path(str(req.get("path") or ""))
        try:
            info = analyze_package(path)
        except SecurityError as exc:
            return {"ok": False, "code": exc.code, "message": _msg(exc.code, lang, **exc.params)}
        info["ok"] = info["signature_state"] == "valid"
        if info["signature_state"] == "absent":
            info["code"] = "signature-missing"
            info["message"] = _msg("signature-missing", lang)
        elif info["signature_state"] in ("invalid", "untrusted"):
            info["code"] = "signature-invalid"
            info["message"] = _msg("signature-invalid", lang)
        else:
            info["message"] = _msg("ok", lang)
        return info
    if action == "scan":
        target = req.get("path")
        return perform_scan(str(target) if target else None, lang,
                            mode=str(req.get("mode") or "quick"),
                            online=bool(req.get("online", True)))
    if action == "avUpdate":
        result = zcav.update_intel(lang)
        _audit({"action": "av-update", "decision": "ok" if result.get("ok") else "failed",
                "code": result.get("code"), "added": result.get("added")})
        return result
    if action == "avHistory":
        return {"ok": True, "items": zcav.scan_history(int(req.get("limit") or 20))}
    if action == "quarantineAdd":
        result = zcav.add_to_quarantine(str(req.get("path") or ""),
                                        threat=str(req.get("threat") or ""),
                                        detail=str(req.get("detail") or ""),
                                        severity=str(req.get("severity") or ""),
                                        lang=lang)
        _audit({"action": "quarantine",
                "decision": "added" if result.get("ok") else "failed",
                "path": str(req.get("path") or ""),
                "threat": str(req.get("threat") or ""),
                "code": result.get("code")})
        return result
    if action == "quarantineList":
        items = zcav.list_quarantine()
        return {"ok": True, "items": items, "count": len(items)}
    if action == "quarantineRestore":
        result = zcav.restore_quarantine(str(req.get("id") or ""), lang)
        _audit({"action": "restore", "decision": "ok" if result.get("ok") else "failed",
                "id": str(req.get("id") or ""), "code": result.get("code")})
        return result
    if action == "quarantineDelete":
        result = zcav.delete_quarantine(str(req.get("id") or ""), lang)
        _audit({"action": "quarantine-delete",
                "decision": "ok" if result.get("ok") else "failed",
                "id": str(req.get("id") or ""), "code": result.get("code")})
        return result
    if action == "refreshPolicy":
        return refresh_policy(lang)
    if action == "policy":
        policy, source = current_policy()
        return {"ok": True, "policy": policy, "policy_source": source,
                "verified": source == "signed"}
    if action == "audit":
        return {"ok": True, "items": recent_audit(int(req.get("limit") or 8))}
    return {"ok": False, "code": "bad-action", "message": f"unknown action: {action}"}


def run_rpc() -> int:
    raw = sys.stdin.read()
    try:
        req = json.loads(raw or "{}")
        if not isinstance(req, dict):
            raise ValueError
    except ValueError:
        print(json.dumps({"ok": False, "code": "bad-request", "message": "invalid JSON"},
                         ensure_ascii=False))
        return 0
    try:
        result = dispatch(req)
    except SecurityError as exc:
        result = {"ok": False, "code": exc.code,
                  "message": _msg(exc.code, str(req.get("lang") or "zh"), **exc.params)}
    except Exception as exc:  # noqa: BLE001
        result = {"ok": False, "code": "internal", "message": str(exc)}
    print(json.dumps(result, ensure_ascii=False, sort_keys=True))
    return 0


def main(argv: Optional[list[str]] = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv and argv[0] == "rpc":
        return run_rpc()

    parser = argparse.ArgumentParser(description="载异 CarOS 本机安全服务")
    parser.add_argument("action", nargs="?", default="status",
                        choices=["status", "levels", "set-level", "policy-check",
                                 "check-install", "verify", "scan", "refresh-policy",
                                 "policy", "audit", "av-update", "av-history",
                                 "quarantine-list", "quarantine-add",
                                 "quarantine-restore", "quarantine-delete"])
    parser.add_argument("target", nargs="?", default="")
    parser.add_argument("--kind", default="")
    parser.add_argument("--level", default="")
    parser.add_argument("--lang", default="zh")
    parser.add_argument("--limit", type=int, default=8)
    parser.add_argument("--mode", default="quick", choices=["quick", "deep"])
    parser.add_argument("--offline", action="store_true")
    parser.add_argument("--threat", default="")
    parser.add_argument("--severity", default="")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)

    action_map = {
        "status": "status",
        "levels": "levels",
        "set-level": "setLevel",
        "policy-check": "policyCheck",
        "check-install": "checkInstall",
        "verify": "verify",
        "scan": "scan",
        "refresh-policy": "refreshPolicy",
        "policy": "policy",
        "audit": "audit",
        "av-update": "avUpdate",
        "av-history": "avHistory",
        "quarantine-list": "quarantineList",
        "quarantine-add": "quarantineAdd",
        "quarantine-restore": "quarantineRestore",
        "quarantine-delete": "quarantineDelete",
    }
    req: dict[str, Any] = {"action": action_map[args.action], "lang": args.lang, "limit": args.limit}
    if args.action == "set-level":
        req["level"] = args.target
        req["confirm"] = True  # 命令行是用户显式操作
    elif args.action in ("policy-check", "check-install", "verify"):
        req["path"] = args.target
        req["kind"] = args.kind
        if args.level:
            req["level"] = args.level
    elif args.action == "scan":
        req["path"] = args.target
        req["mode"] = args.mode
        req["online"] = not args.offline
    elif args.action == "quarantine-add":
        req["path"] = args.target
        req["threat"] = args.threat
        req["severity"] = args.severity
    elif args.action in ("quarantine-restore", "quarantine-delete"):
        req["id"] = args.target

    try:
        result = dispatch(req)
    except SecurityError as exc:
        result = {"ok": False, "code": exc.code, "message": _msg(exc.code, args.lang, **exc.params)}

    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True))
    else:
        print(result.get("message", "ok"))
        if result.get("code"):
            print(f"code: {result['code']}")
        print(json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True))
    return 0 if result.get("ok") else 1


if __name__ == "__main__":
    raise SystemExit(main())
