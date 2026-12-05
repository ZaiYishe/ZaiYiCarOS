#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""ZaiyiAV —— 载异自研防病毒引擎（纯标准库，零外部依赖）

两种查杀模式
------------
quick  快速查杀：只做可疑行为 / 启发式检查，不联网，适合安装前预检与日常巡检。
deep   深度查杀：启发式 + 本地病毒库哈希比对 + 联网威胁情报比对（AlienVault OTX，
       配置 MalwareBazaar Auth-Key 时同时查询），适合用户主动发起的全盘检查。

特征库分三层
------------
* ``av/baseline.json``        随系统内置的典型样本与行为规则
* ``<state>/av/intel.json``   在线更新 / 联网判定累积的病毒库缓存
* 联网判定结果会写回 intel.json，因此深度查杀一次后，断网也能命中同一文件。
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import io
import json
import os
import platform
import posixpath
import re
import shutil
import sys
import tarfile
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
import zipfile
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from pathlib import Path

ENGINE_NAME = "ZaiyiAV"
ENGINE_VERSION = "1.0.0"
DB_SCHEMA = 1

OTX_ENDPOINT = "https://otx.alienvault.com/api/v1/indicators/file/{hash}/general"
BAZAAR_ENDPOINT = "https://mb-api.abuse.ch/api/v1/"
USER_AGENT = "ZaiyiAV/%s" % ENGINE_VERSION

QUICK_MAX_FILES = 4000
DEEP_MAX_FILES = 20000
QUICK_MAX_BYTES = 4 * 1024 * 1024
DEEP_MAX_BYTES = 16 * 1024 * 1024
QUICK_BUDGET = 45.0
DEEP_BUDGET = 120.0
ENTRY_MAX_BYTES = 2 * 1024 * 1024
ARCHIVE_MAX_ENTRIES = 3000
ARCHIVE_HEAD_BYTES = 4096
# 嵌套归档最多再展开两层，配合时间/字节预算避免压缩炸弹放大。
MAX_ARCHIVE_DEPTH = 2
ZIP_MAGICS = (b"PK\x03\x04", b"PK\x05\x06", b"PK\x07\x08")
TAR_SUFFIXES = (".tar", ".tar.gz", ".tgz", ".tar.bz2", ".tar.xz", ".tar.zst")

# 情报更新签名域与规则上限（M-03）。
INTEL_DOMAIN = b"ZAIYI-AV-INTEL-v1\n"
INTEL_MAX_RULES = 500
INTEL_MAX_PATTERNS = 32
INTEL_MAX_PATTERN_LEN = 2000

SCRIPT_EXTS = {
    ".sh", ".bash", ".zsh", ".ksh", ".py", ".pl", ".rb", ".php", ".phtml",
    ".js", ".vbs", ".ps1", ".bat", ".cmd", ".qml", ".service", ".timer", ".json", ".txt", "",
}
EXEC_EXTS = {
    ".exe", ".dll", ".so", ".elf", ".bin", ".sys", ".scr", ".com", ".msi",
    ".apk", ".appimage", ".deb", ".rpm", ".jar", ".dex",
}
ARCHIVE_SUFFIXES = (".zip", ".apk", ".jar", ".deb", ".rpm", ".appimage",
                    ".tar.gz", ".tgz", ".tar.bz2", ".tar.xz", ".tar.zst")
MEDIA_EXTS = {
    ".jpg", ".jpeg", ".png", ".gif", ".bmp", ".webp", ".svg", ".mp3", ".wav",
    ".flac", ".mp4", ".mkv", ".avi", ".mov", ".pdf", ".txt", ".doc", ".xls",
    ".ppt", ".docx", ".xlsx", ".pptx", ".csv", ".json",
}
HASH_EXTS = SCRIPT_EXTS | EXEC_EXTS

MESSAGES = {
    "clean": {"zh": "未发现威胁", "en": "No threats found"},
    "infected": {"zh": "发现 {n} 个威胁", "en": "{n} threat(s) found"},
    "no-targets": {"zh": "没有可扫描的目标", "en": "No scan targets"},
    "update-ok": {"zh": "病毒库已更新，新增 {n} 条特征", "en": "Signature database updated, {n} new signatures"},
    "update-local": {"zh": "未配置在线病毒库源，继续使用内置特征库", "en": "No online signature source configured; using the built-in database"},
    "update-failed": {"zh": "在线病毒库更新失败，继续使用本地特征库", "en": "Online signature update failed; keeping the local database"},
    "quarantine-ok": {"zh": "已隔离 {name}", "en": "Quarantined {name}"},
    "quarantine-failed": {"zh": "隔离失败：{reason}", "en": "Quarantine failed: {reason}"},
    "quarantine-missing": {"zh": "隔离记录不存在", "en": "Quarantine entry not found"},
    "restore-ok": {"zh": "已恢复 {name}", "en": "Restored {name}"},
    "restore-failed": {"zh": "恢复失败：{reason}", "en": "Restore failed: {reason}"},
    "delete-ok": {"zh": "已删除隔离文件", "en": "Quarantined file deleted"},
    "delete-failed": {"zh": "删除失败：{reason}", "en": "Delete failed: {reason}"},
    "protected": {"zh": "系统关键路径受保护，不能隔离", "en": "Protected system path; quarantine refused"},
    "not-file": {"zh": "目标不是普通文件", "en": "Target is not a regular file"},
    "symlink": {"zh": "目标为符号链接，拒绝处理", "en": "Target is a symbolic link and was refused"},
    "outside-root": {"zh": "目标不在允许的扫描目录内", "en": "Target is outside the allowed scan roots"},
    "update-unsigned": {"zh": "病毒库更新缺少有效签名，已拒绝", "en": "Signature update is unsigned and was rejected"},
    "update-signature-invalid": {"zh": "病毒库更新签名校验失败，已拒绝", "en": "Signature update failed verification and was rejected"},
    "scan-path-denied": {"zh": "出于安全考虑，不允许扫描该路径", "en": "Scanning this path is not allowed"},
}

# 路径层面发现的固定文案（不放进 JSON，避免特征库被污染）
PATH_MESSAGES = {
    "double-extension": {
        "name": "Suspicious.DoubleExtension", "severity": "medium", "family": "Suspicious",
        "zh": "使用双扩展名伪装文件类型", "en": "Uses a double extension to disguise the file type",
    },
    "masquerade": {
        "name": "Suspicious.Masquerade", "severity": "high", "family": "Suspicious",
        "zh": "可执行文件伪装成图片/文档等普通文件", "en": "Executable disguised as an image or document",
    },
    "setuid": {
        "name": "PrivilegeEscalation.Setuid", "severity": "medium", "family": "Suspicious",
        "zh": "应用目录中存在 setuid/setgid 可执行文件", "en": "setuid/setgid executable found in an application directory",
    },
    "world-writable": {
        "name": "Suspicious.WorldWritableExec", "severity": "low", "family": "Suspicious",
        "zh": "可执行文件允许任意用户写入", "en": "Executable is world-writable",
    },
    "hidden-exec": {
        "name": "Suspicious.HiddenExecutable", "severity": "medium", "family": "Suspicious",
        "zh": "隐藏的可执行文件", "en": "Hidden executable file",
    },
    "archive-escape": {
        "name": "Suspicious.ArchiveEscape", "severity": "high", "family": "Suspicious",
        "zh": "压缩包包含越界路径，可写到安装目录之外", "en": "Archive contains a path traversal entry",
    },
    "archive-symlink": {
        "name": "Suspicious.ArchiveSymlink", "severity": "medium", "family": "Suspicious",
        "zh": "压缩包包含符号链接，可能指向系统路径", "en": "Archive contains a symbolic link that may escape the install root",
    },
    "zip-bomb": {
        "name": "Suspicious.ZipBomb", "severity": "medium", "family": "Suspicious",
        "zh": "压缩比异常，疑似压缩炸弹", "en": "Abnormal compression ratio, possible zip bomb",
    },
    "symlink-escape": {
        "name": "Suspicious.SymlinkEscape", "severity": "medium", "family": "Suspicious",
        "zh": "符号链接指向扫描目录之外", "en": "Symbolic link points outside the scanned directory",
    },
    "corrupt-archive": {
        "name": "Suspicious.CorruptArchive", "severity": "low", "family": "Suspicious",
        "zh": "压缩包结构损坏或无法解析", "en": "Archive is corrupt or cannot be parsed",
    },
}


def _msg(key, lang="zh", **kwargs):
    item = MESSAGES.get(key, {})
    text = item.get("en" if lang == "en" else "zh", key)
    try:
        return text.format(**kwargs)
    except Exception:
        return text


def _now():
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


_ENV_WARNED = set()


def _env_override_allowed():
    """安全相关环境变量只允许在开发期通过显式开关覆盖。"""
    value = str(os.environ.get("ZC_SECURITY_ALLOW_ENV_OVERRIDE") or "").strip().lower()
    return value in ("1", "true", "yes", "on")


def _env_override(name):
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


def state_dir():
    """与 zcsecurity.py 保持一致的状态目录，病毒库与隔离区位于其 av/ 子目录。"""
    override = os.environ.get("ZC_AV_STATE_DIR") or os.environ.get("ZC_SECURITY_STATE_DIR")
    if override:
        base = Path(override)
    elif platform.system() == "Windows":
        root = os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")
        base = Path(root) / "zcarplay" / "security"
    else:
        root = os.environ.get("XDG_STATE_HOME") or str(Path.home() / ".local" / "state")
        base = Path(root) / "zcarplay" / "security"
    return base / "av"


def _av_dir():
    path = state_dir()
    path.mkdir(parents=True, exist_ok=True)
    return path


def _intel_path():
    return _av_dir() / "intel.json"


def _history_path():
    return _av_dir() / "history.json"


def _quarantine_dir():
    path = _av_dir() / "quarantine"
    path.mkdir(parents=True, exist_ok=True)
    return path


def _baseline_path():
    override = _env_override("ZC_AV_BASELINE")
    if override:
        return Path(override)
    return Path(__file__).resolve().parent / "av" / "baseline.json"


def _is_engine_asset(path):
    """引擎自身的特征库 / 状态文件不参与扫描，也禁止被隔离。"""
    try:
        target = Path(path).resolve()
    except OSError:
        target = Path(path).absolute()
    try:
        target.relative_to(state_dir().resolve())
        return True
    except ValueError:
        pass
    try:
        return target == _baseline_path().resolve()
    except OSError:
        return False


def _read_json(path, default):
    try:
        with open(path, "r", encoding="utf-8") as handle:
            data = json.load(handle)
        return data if isinstance(data, dict) else default
    except Exception:
        return default


def _write_json(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    with open(tmp, "w", encoding="utf-8") as handle:
        json.dump(data, handle, ensure_ascii=False, indent=2, sort_keys=False)
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(tmp, path)


def _norm_ext(ext):
    ext = (ext or "").lower()
    for suffix in (".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst"):
        if ext.endswith(suffix):
            return suffix
    return os.path.splitext(ext)[1]


def _file_ext(name):
    name = str(name or "").lower()
    for suffix in (".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst"):
        if name.endswith(suffix):
            return suffix
    return os.path.splitext(name)[1]


_BASELINE_CACHE = {"key": None, "data": None}


def load_baseline():
    path = _baseline_path()
    try:
        mtime = path.stat().st_mtime
    except OSError:
        return {"schema": DB_SCHEMA, "version": "0", "updated_at": "", "samples": [], "rules": [], "apk_combos": []}
    # 缓存键必须同时包含路径：切换 ZC_AV_BASELINE 时 mtime 可能相同。
    key = (str(path), mtime)
    if _BASELINE_CACHE["key"] == key and _BASELINE_CACHE["data"] is not None:
        return _BASELINE_CACHE["data"]
    data = _read_json(path, {})
    if not data.get("rules"):
        data = {"schema": DB_SCHEMA, "version": "0", "updated_at": "", "samples": [], "rules": [], "apk_combos": []}
    _BASELINE_CACHE["key"] = key
    _BASELINE_CACHE["data"] = data
    return data


def load_intel():
    data = _read_json(_intel_path(), {})
    if not isinstance(data, dict):
        data = {}
    data.setdefault("samples", [])
    data.setdefault("rules", [])
    data.setdefault("online_cache", {})
    return data


def _normalize_samples(items):
    out = {}
    if isinstance(items, dict):
        iterable = []
        for key, value in items.items():
            if isinstance(value, dict):
                entry = dict(value)
                entry.setdefault("sha256", key)
                iterable.append(entry)
        items = iterable
    for entry in items or []:
        if not isinstance(entry, dict):
            continue
        sha = str(entry.get("sha256") or "").lower()
        if not re.fullmatch(r"[0-9a-f]{64}", sha):
            continue
        item = dict(entry)
        item["sha256"] = sha
        item["name"] = str(item.get("name") or "Malware.Generic")
        item["severity"] = str(item.get("severity") or "high")
        item["family"] = str(item.get("family") or "Malware")
        out[sha] = item
    return out


# 明显灾难性回溯：量词包裹的分组再被量词修饰，如 (a+)+、(.*)*。
_CATASTROPHIC_RE = re.compile(
    r"\([^()]*(?:[+*]|\{\d*,?\d*\})[^()]*\)\s*(?:[+*?]|\{\d*,?\d*\})"
)


def _regex_rule_safe(pattern):
    """限制单条正则长度、拒绝编译失败与明显灾难性回溯模式（M-03）。"""
    text = str(pattern)
    if not text or len(text) > INTEL_MAX_PATTERN_LEN:
        return False
    if _CATASTROPHIC_RE.search(text):
        return False
    try:
        re.compile(text.encode("utf-8"), re.IGNORECASE | re.MULTILINE)
    except (re.error, ValueError):
        return False
    return True


def _valid_rules(items):
    out = []
    for entry in items or []:
        if not isinstance(entry, dict):
            continue
        if len(out) >= INTEL_MAX_RULES:
            break
        if not entry.get("id") or not entry.get("patterns"):
            continue
        if entry.get("kind") not in ("literal", "regex", "utf16"):
            continue
        patterns = entry.get("patterns")
        if not isinstance(patterns, (list, tuple)):
            continue
        patterns = [p for p in patterns[:INTEL_MAX_PATTERNS] if str(p)]
        if not patterns:
            continue
        if entry.get("kind") == "regex":
            patterns = [p for p in patterns if _regex_rule_safe(p)]
            if not patterns:
                continue
        rule = dict(entry)
        rule["patterns"] = patterns
        rule["name"] = str(rule.get("name") or rule.get("id"))
        rule["severity"] = str(rule.get("severity") or "medium")
        rule["family"] = str(rule.get("family") or "Malware")
        rule["modes"] = list(rule.get("modes") or ["quick", "deep"])
        rule["extensions"] = [str(x).lower() for x in (rule.get("extensions") or [])]
        out.append(rule)
    return out


def database():
    """合并内置库与在线缓存；返回扫描器直接使用的结构。"""
    base = load_baseline()
    intel = load_intel()
    baseline_samples = _normalize_samples(base.get("samples"))
    intel_samples = _normalize_samples(intel.get("samples"))
    rules = _valid_rules(base.get("rules"))
    seen_rule_ids = set(rule["id"] for rule in rules)
    for rule in _valid_rules(intel.get("rules")):
        if rule["id"] in seen_rule_ids:
            continue
        seen_rule_ids.add(rule["id"])
        rules.append(rule)
    samples = dict(baseline_samples)
    samples.update(intel_samples)
    version = base.get("version") or "0"
    if intel.get("version"):
        version = str(intel.get("version"))
    updated = intel.get("updated_at") or base.get("updated_at") or ""
    sources = ["builtin"]
    if intel.get("version"):
        sources.append("online")
    return {
        "version": version,
        "updated_at": updated,
        "samples": samples,
        "baseline_samples": baseline_samples,
        "rules": rules,
        "apk_combos": list(base.get("apk_combos") or []) + list(intel.get("apk_combos") or []),
        "online_cache": intel.get("online_cache") or {},
        "sources": sources,
    }


_RULE_CACHE = {"stamp": None, "compiled": {}}


def _rules_fingerprint(rules):
    """规则内容指纹：同版本同数量但内容不同时也不能复用编译缓存。"""
    digest = hashlib.sha256()
    for rule in rules:
        digest.update(str(rule.get("id") or "").encode("utf-8"))
        digest.update(b"\x00")
        digest.update(str(rule.get("kind") or "").encode("utf-8"))
        digest.update(b"\x00")
        for pattern in rule.get("patterns") or []:
            digest.update(str(pattern).encode("utf-8"))
            digest.update(b"\x01")
        for ext in rule.get("extensions") or []:
            digest.update(str(ext).encode("utf-8"))
            digest.update(b"\x02")
    return digest.hexdigest()


def _compiled_rules(mode):
    db = database()
    stamp = (db["version"], len(db["rules"]), _rules_fingerprint(db["rules"]), mode)
    if _RULE_CACHE["stamp"] != stamp:
        _RULE_CACHE["compiled"] = {}
        _RULE_CACHE["stamp"] = stamp
    if mode in _RULE_CACHE["compiled"]:
        return _RULE_CACHE["compiled"][mode]
    compiled = []
    for rule in db["rules"]:
        if mode == "quick" and "quick" not in rule["modes"]:
            continue
        patterns = []
        try:
            if rule["kind"] == "regex":
                patterns = [re.compile(str(p).encode("utf-8"), re.IGNORECASE | re.MULTILINE) for p in rule["patterns"]]
            elif rule["kind"] == "literal":
                patterns = [str(p).encode("utf-8").lower() for p in rule["patterns"] if str(p)]
            else:
                patterns = [str(p) for p in rule["patterns"] if str(p)]
        except re.error:
            continue
        if not patterns:
            continue
        item = dict(rule)
        item["_patterns"] = patterns
        compiled.append(item)
    _RULE_CACHE["compiled"][mode] = compiled
    return compiled


def engine_status():
    db = database()
    return {
        "engine": ENGINE_NAME,
        "available": True,
        "version": ENGINE_VERSION,
        "database": db["version"],
        "database_version": db["version"],
        "database_updated_at": db["updated_at"],
        "signatures": len(db["samples"]),
        "rules": len(db["rules"]),
        "sources": db["sources"],
        "modes": ["quick", "deep"],
        "online": {
            "provider": "AlienVault OTX",
            "enabled": _online_enabled(),
            "cached": len(db["online_cache"]),
        },
        "detail": "ok",
    }


def _online_enabled():
    if os.environ.get("ZC_AV_OFFLINE", "").strip() in ("1", "true", "yes"):
        return False
    return os.environ.get("ZC_AV_ONLINE", "1").strip() not in ("0", "false", "no")


def _sha256_file(path, limit=None):
    digest = hashlib.sha256()
    read = 0
    try:
        with open(path, "rb") as handle:
            while True:
                chunk = handle.read(1024 * 256)
                if not chunk:
                    break
                digest.update(chunk)
                read += len(chunk)
                if limit is not None and read >= limit:
                    break
    except OSError:
        return ""
    return digest.hexdigest()


def _read_prefix(path, limit):
    try:
        with open(path, "rb") as handle:
            return handle.read(limit)
    except OSError:
        return b""


def _unsafe_member(name):
    text = str(name or "").replace("\\", "/")
    if text.startswith("/") or re.match(r"^[A-Za-z]:", text):
        return True
    parts = [part for part in text.split("/") if part not in ("", ".")]
    return any(part == ".." for part in parts)


# 用户数据目录：系统/配置根目录下的这些子路径允许被隔离。
_USER_DATA_DIRS = frozenset({
    "Downloads", "Desktop", "Documents", "Pictures", "Music", "Videos",
    "Public", "Templates", "下载", "桌面", "文档", "图片", "音乐", "视频",
})
# 系统与配置根目录：其本身及非数据子路径一律受保护。
_PROTECTED_POSIX_ROOTS = (
    "/root", "/home", "/opt", "/usr", "/usr/local", "/srv", "/var",
    "/etc", "/bin", "/sbin", "/boot", "/lib", "/lib64", "/proc", "/sys",
    "/dev", "/run",
)

# L-04：允许被扫描/隔离的路径根（按 realpath 判定）。
_SCAN_ROOTS_POSIX = (
    "/home", "/root/Downloads", "/root/.local/share/zcarplay",
    "/media", "/mnt", "/tmp", "/opt", "/srv",
    os.path.expanduser("~/.local/share/zcarplay"),
    os.path.expanduser("~/.local/state/zcarplay"),
    os.path.expanduser("~/.cache/zcarplay"),
)


def _posix_path_protected(raw):
    """判断 POSIX 路径是否受保护；允许用户下载/文档等数据子目录。"""
    # 必须用 posixpath：Windows 上 os.path.normpath 会把 / 变成 \，导致判定失效。
    text = posixpath.normpath(str(raw or "").replace("\\", "/"))
    if not text.startswith("/"):
        return False
    if text == "/":
        return True
    for root in _PROTECTED_POSIX_ROOTS:
        if text == root:
            return True
        if not text.startswith(root + "/"):
            continue
        rel = text[len(root) + 1:]
        if root == "/root":
            return rel.split("/", 1)[0] not in _USER_DATA_DIRS
        if root == "/home":
            parts = rel.split("/")
            if len(parts) >= 2 and parts[1] in _USER_DATA_DIRS:
                return False
            return True
        return True
    return False


def _is_protected_path(path):
    try:
        target = Path(path).resolve()
    except OSError:
        target = Path(path).absolute()
    av_root = state_dir().resolve()
    try:
        target.relative_to(av_root)
        return True
    except ValueError:
        pass
    if _is_engine_asset(target):
        return True
    if platform.system() == "Windows":
        raw = str(target).lower()
        prefixes = [
            os.environ.get("SystemRoot", r"C:\Windows").lower(),
            os.environ.get("ProgramFiles", r"C:\Program Files").lower(),
            os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)").lower(),
            r"C:\ProgramData".lower(),
        ]
        return any(raw == prefix or raw.startswith(prefix + os.sep) for prefix in prefixes)
    return _posix_path_protected(str(target))


def _posix_scan_allowed(raw):
    """POSIX 扫描目标白名单：只允许用户数据、可移动介质与应用目录。"""
    text = posixpath.normpath(str(raw or "").replace("\\", "/"))
    if not text.startswith("/") or text == "/":
        return False
    for root in _SCAN_ROOTS_POSIX:
        if text == root or text.startswith(root.rstrip("/") + "/"):
            return True
    return False


def is_allowed_scan_target(path):
    """扫描/隔离目标是否位于允许的根目录内（不解析符号链接之外的东西）。"""
    try:
        real = Path(str(path or "")).expanduser().resolve()
    except OSError:
        real = Path(str(path or "")).expanduser().absolute()
    if platform.system() == "Windows":
        roots = [Path.home()]
        for key in ("LOCALAPPDATA", "APPDATA"):
            value = os.environ.get(key)
            if value:
                roots.append(Path(value))
        raw = str(real).lower()
        for root in roots:
            try:
                base = str(root.resolve()).lower().rstrip("\\/")
            except OSError:
                base = str(root).lower().rstrip("\\/")
            if raw == base or raw.startswith(base + os.sep):
                return True
        return False
    return _posix_scan_allowed(str(real))


def _suspicious_double_extension(name):
    ext = _file_ext(name)
    if ext not in EXEC_EXTS and ext not in (".sh", ".bat", ".cmd", ".ps1", ".vbs", ".js"):
        return False
    stem = str(name)[: -len(ext)] if ext else str(name)
    inner = _file_ext(stem)
    return inner in (".pdf", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx",
                     ".jpg", ".jpeg", ".png", ".gif", ".mp3", ".mp4", ".txt", ".csv")


def _looks_executable(blob):
    if not blob:
        return False
    if blob.startswith(b"\x7fELF"):
        return True
    if blob.startswith(b"MZ"):
        return True
    if blob.startswith(b"#!"):
        return True
    return False


SCRIPT_MARKERS = (
    b"<?php", b"<script", b"powershell", b"wscript", b"cscript",
    b"eval(", b"exec(", b"system(", b"subprocess.", b"import os",
    b"base64 -d", b"/dev/tcp/",
)


def _content_kind(blob):
    """按内容前缀识别可执行/脚本类型，用于击穿扩展名伪装。"""
    if not blob:
        return ""
    if blob.startswith(b"\x7fELF"):
        return "elf"
    if blob.startswith(b"MZ"):
        return "pe" if b"PE\x00\x00" in blob[:4096] else "mz"
    if blob.startswith(b"#!"):
        return "shebang"
    head = blob[:8192].lower()
    for marker in SCRIPT_MARKERS:
        if marker in head:
            return "script"
    return ""


def _has_magic(path, magic):
    try:
        with open(str(path), "rb") as handle:
            return handle.read(len(magic)) == magic
    except OSError:
        return False


class _MemberReader(object):
    """限定长度的只读视图：让 tarfile 流式读取 ar 归档中的单个成员。"""

    def __init__(self, handle, size):
        self._handle = handle
        self._start = handle.tell()
        self._size = max(0, int(size))
        self._pos = 0

    def readable(self):
        return True

    def seekable(self):
        return True

    def tell(self):
        return self._pos

    def read(self, size=-1):
        remaining = self._size - self._pos
        if remaining <= 0:
            return b""
        if size is None or size < 0 or size > remaining:
            size = remaining
        data = self._handle.read(size)
        self._pos += len(data)
        return data

    def seek(self, offset, whence=0):
        if whence == 0:
            pos = offset
        elif whence == 1:
            pos = self._pos + offset
        else:
            pos = self._size + offset
        self._pos = max(0, min(pos, self._size))
        self._handle.seek(self._start + self._pos)
        return self._pos


class Scanner(object):
    def __init__(self, mode="quick", lang="zh", online=True):
        self.mode = "deep" if str(mode).lower() == "deep" else "quick"
        self.lang = "en" if lang == "en" else "zh"
        self.online = bool(online) and self.mode == "deep" and _online_enabled()
        self.db = database()
        self.rules = _compiled_rules(self.mode)
        self.threats = []
        self.seen = set()
        self.hash_cache = {}
        self.online_candidates = []
        self.online_seen = set()
        self.online_used = 0
        self.online_errors = []
        self.online_hits = 0
        self.scanned_files = 0
        self.scanned_bytes = 0
        self.truncated = False
        self.deadline = time.time() + (DEEP_BUDGET if self.mode == "deep" else QUICK_BUDGET)
        self.max_files = DEEP_MAX_FILES if self.mode == "deep" else QUICK_MAX_FILES
        self.max_bytes = DEEP_MAX_BYTES if self.mode == "deep" else QUICK_MAX_BYTES
        self.root = None
        max_online = os.environ.get("ZC_AV_ONLINE_MAX", "6")
        try:
            self.max_online = max(0, min(20, int(max_online)))
        except ValueError:
            self.max_online = 6

    # ── 结果收集 ────────────────────────────────────────
    def _detail(self, item):
        desc = item.get("desc") or item.get("detail") or {}
        if isinstance(desc, dict):
            text = desc.get("en" if self.lang == "en" else "zh") or desc.get("zh") or desc.get("en")
            if text:
                return str(text)
        elif desc:
            return str(desc)
        return str(item.get("name") or "")

    def add(self, path, name, severity, family, source, detail, rule="", container="", sha=""):
        key = (str(path), str(container), str(name), str(rule))
        if key in self.seen:
            return
        self.seen.add(key)
        self.threats.append({
            "file": str(path),
            "container": str(container),
            "threat": str(name),
            "name": str(name),
            "severity": str(severity or "medium"),
            "family": str(family or "Malware"),
            "source": str(source),
            "detail": str(detail or ""),
            "rule": str(rule),
            "sha256": str(sha or ""),
        })

    def _add_path_finding(self, path, key, container=""):
        info = PATH_MESSAGES.get(key)
        if not info:
            return
        self.add(path, info["name"], info["severity"], info["family"], "heuristic",
                 info.get("en" if self.lang == "en" else "zh"), key, container)

    # ── 遍历 ────────────────────────────────────────────
    def scan_target(self, target):
        path = Path(str(target)).expanduser()
        if not path.exists() and not path.is_symlink():
            return
        if path.is_symlink():
            # 显式扫描符号链接时它没有父级上下文，以自身所在目录作为判定根，
            # 否则 _check_symlink 会因 root 为空而永远不报越界。
            self.root = path.parent
            self._check_symlink(path)
            return
        if path.is_file():
            self.root = path.parent
            self._scan_file(path)
            return
        if path.is_dir():
            self.root = path
            for base, dirs, files in os.walk(str(path), followlinks=False):
                dirs[:] = [d for d in dirs if d not in (".git", "node_modules", "__pycache__")]
                dirs[:] = [d for d in dirs if not (Path(base) / d).is_symlink()]
                for name in files:
                    if self._budget_exhausted():
                        return
                    item = Path(base) / name
                    if item.is_symlink():
                        self._check_symlink(item)
                        continue
                    self._scan_file(item)

    def _budget_exhausted(self):
        if time.time() > self.deadline or self.scanned_files >= self.max_files:
            self.truncated = True
            return True
        return False

    def _check_symlink(self, path):
        if self.root is None:
            return
        try:
            target = path.resolve()
            root = self.root.resolve()
            target.relative_to(root)
        except (OSError, ValueError):
            self._add_path_finding(path, "symlink-escape")

    # ── 单文件 ──────────────────────────────────────────
    def _scan_file(self, path):
        if _is_engine_asset(path):
            return
        if self._budget_exhausted():
            return
        try:
            stat = path.stat()
        except OSError:
            return
        if not stat.st_size and not path.is_file():
            return
        self.scanned_files += 1
        name = path.name
        ext = _file_ext(name)

        # 1) 路径与权限启发式
        if _suspicious_double_extension(name):
            self._add_path_finding(path, "double-extension")
        if stat.st_mode & 0o6000:
            self._add_path_finding(path, "setuid")
        if stat.st_mode & 0o002 and stat.st_mode & 0o111:
            self._add_path_finding(path, "world-writable")
        if name.startswith(".") and stat.st_mode & 0o111:
            self._add_path_finding(path, "hidden-exec")

        lower = name.lower()
        is_archive = lower.endswith(ARCHIVE_SUFFIXES) or lower.endswith(".zui")
        # H-01：归档类即使超过大小上限也必须枚举成员扫描，不能整体跳过。
        if stat.st_size > self.max_bytes and not is_archive:
            return
        blob = _read_prefix(path, min(stat.st_size, 8 * 1024 * 1024))
        self.scanned_bytes += len(blob)

        if _looks_executable(blob) and ext in MEDIA_EXTS:
            self._add_path_finding(path, "masquerade")

        # 2) 行为 / 特征规则
        self._scan_blob(blob, path, str(path), ext)

        # 3) 哈希比对（快速模式只查内置典型样本，深度模式查完整本地库）
        should_hash = (ext in HASH_EXTS) or self.mode == "deep" or bool(self.threats and self._file_flagged(path))
        sha = ""
        if should_hash:
            sha = self._sha256(path)
            samples = self.db["baseline_samples"] if self.mode == "quick" else self.db["samples"]
            sample = samples.get(sha) if sha else None
            if sample:
                self.add(path, sample.get("name"), sample.get("severity"), sample.get("family"),
                         "signature", self._detail(sample), "hash", sha=sha)
            if self.mode == "deep" and sha and not sample:
                self._maybe_online(path, sha, ext)

        # 4) 压缩包 / 安装包结构检查
        # 注意：.deb/.rpm/.appimage 也出现在 ARCHIVE_SUFFIXES 中，必须先于 tar 分发，
        # 否则会被当成 tar 解析并产生 corrupt-archive 误报、且内容不会被扫描。
        if lower.endswith((".zip", ".apk", ".jar", ".zui")):
            self._scan_zip(path, ext)
        elif lower.endswith(".deb"):
            self._scan_deb(path)
        elif lower.endswith(".rpm"):
            self._scan_rpm(path, blob)
        elif lower.endswith(".appimage"):
            self._scan_appimage(path, blob)
        elif lower.endswith(ARCHIVE_SUFFIXES):
            self._scan_tar(path)

    def _file_flagged(self, path):
        target = str(path)
        return any(item["file"] == target for item in self.threats)

    def _sha256(self, path):
        key = str(path)
        if key not in self.hash_cache:
            self.hash_cache[key] = _sha256_file(path)
        return self.hash_cache[key]

    def _scope_ok(self, rule, ext):
        exts = rule.get("extensions") or []
        if not exts:
            return True
        return ext in exts or (ext == "" and "" in exts)

    def _scan_blob(self, blob, path, container_path, ext):
        if not blob:
            return
        for rule in self.rules:
            if not self._scope_ok(rule, ext):
                continue
            if self._rule_hits(rule, blob):
                self.add(path, rule.get("name"), rule.get("severity"), rule.get("family"),
                         "heuristic", self._detail(rule), rule.get("id"), container=container_path,
                         sha=self.hash_cache.get(str(path), ""))
                if sum(1 for t in self.threats if t["file"] == str(path)) >= 6:
                    return

    def _rule_hits(self, rule, blob):
        try:
            if rule["kind"] == "regex":
                for pattern in rule["_patterns"]:
                    if pattern.search(blob):
                        return True
                return False
            if rule["kind"] == "literal":
                haystack = blob.lower()
                return any(pattern in haystack for pattern in rule["_patterns"])
            if rule["kind"] == "utf16":
                text = blob.decode("utf-16-le", "ignore")
                return any(pattern.lower() in text.lower() for pattern in rule["_patterns"])
        except Exception:
            return False
        return False

    # ── 压缩包 ──────────────────────────────────────────
    def _scan_zip(self, path, outer_ext, depth=0, data=None, prefix=None):
        try:
            archive = zipfile.ZipFile(io.BytesIO(data)) if data is not None \
                else zipfile.ZipFile(str(path))
        except Exception:
            if depth == 0:
                self._add_path_finding(path, "corrupt-archive")
            return
        # 嵌套归档的容器路径要逐层拼接，威胁报告才能定位到内层文件。
        base = prefix or str(path)
        entry_count = 0
        manifest = b""
        with archive:
            for info in archive.infolist():
                if entry_count >= ARCHIVE_MAX_ENTRIES or self._budget_exhausted():
                    self.truncated = True
                    break
                entry_count += 1
                name = info.filename
                if info.is_dir():
                    continue
                if _unsafe_member(name):
                    self.add(path, "Suspicious.ArchiveEscape", "high", "Suspicious", "heuristic",
                             PATH_MESSAGES["archive-escape"][self.lang], "archive-escape", name)
                    continue
                mode = (info.external_attr >> 16) & 0o170000
                if mode == 0o120000:
                    self.add(path, "Suspicious.ArchiveSymlink", "medium", "Suspicious", "heuristic",
                             PATH_MESSAGES["archive-symlink"][self.lang], "archive-symlink", name)
                    continue
                if mode not in (0, 0o100000):  # 设备/FIFO 等特殊条目
                    continue
                if info.file_size > 8 * 1024 * 1024 and info.compress_size > 0:
                    if info.file_size / float(info.compress_size) > 200:
                        self.add(path, "Suspicious.ZipBomb", "medium", "Suspicious", "heuristic",
                                 PATH_MESSAGES["zip-bomb"][self.lang], "zip-bomb", name)
                if _suspicious_double_extension(name):
                    self.add(path, "Suspicious.DoubleExtension", "medium", "Suspicious", "heuristic",
                             PATH_MESSAGES["double-extension"][self.lang], "double-extension", name)
                entry_ext = _file_ext(name)
                if name.lower() == "androidmanifest.xml":
                    try:
                        manifest = archive.read(info)[: 1024 * 1024]
                    except Exception:
                        manifest = b""
                # 先读前缀做内容识别，扩展名伪装成 .png/.dat 也能命中。
                try:
                    with archive.open(info) as handle:
                        head = handle.read(ARCHIVE_HEAD_BYTES)
                        kind = _content_kind(head)
                        nested = (entry_ext in ARCHIVE_SUFFIXES or entry_ext in TAR_SUFFIXES
                                  or head.startswith(ZIP_MAGICS))
                        need_scan = (entry_ext in HASH_EXTS or entry_ext in SCRIPT_EXTS
                                     or name.lower() == "manifest.json" or bool(kind))
                        if need_scan or nested:
                            payload = head + handle.read(max(0, ENTRY_MAX_BYTES - len(head)))
                        else:
                            payload = head
                except Exception:
                    continue
                self.scanned_bytes += len(head)
                if kind and entry_ext in MEDIA_EXTS:
                    self.add(path, "Suspicious.Masquerade", "high", "Suspicious", "heuristic",
                             PATH_MESSAGES["masquerade"][self.lang], "masquerade", name)
                # 嵌套归档递归深度受限，且沿用同一时间/字节预算。
                if nested and depth < MAX_ARCHIVE_DEPTH and payload:
                    inner = "%s!%s" % (base, name)
                    if payload.startswith(ZIP_MAGICS):
                        self._scan_zip(path, entry_ext, depth + 1, data=payload, prefix=inner)
                    else:
                        self._scan_tar_fileobj(path, io.BytesIO(payload), inner)
                if not need_scan:
                    continue
                self._scan_blob(payload, path, "%s!%s" % (base, name), entry_ext)
            if outer_ext == ".apk" and manifest:
                self._scan_apk_permissions(path, manifest)

    def _scan_apk_permissions(self, path, blob):
        permissions = set()
        try:
            for match in re.findall(rb"android\.permission\.[A-Z0-9_]+", blob):
                permissions.add(match.decode("ascii", "ignore"))
        except Exception:
            pass
        try:
            text = blob.decode("utf-16-le", "ignore")
            permissions.update(re.findall(r"android\.permission\.[A-Z0-9_]+", text))
        except Exception:
            pass
        if not permissions:
            return
        for combo in self.db.get("apk_combos") or []:
            requires = combo.get("requires") or []
            if requires and all(item in permissions for item in requires):
                self.add(path, combo.get("name"), combo.get("severity"), combo.get("family"),
                         "heuristic", self._detail(combo), "apk-combo")

    def _scan_tar(self, path):
        try:
            archive = tarfile.open(str(path), "r:*")
        except Exception:
            # Python 的 tarfile 不支持 zstd；带 zstd 魔数的包不是损坏，
            # 只是当前运行时解不开，静默跳过而不是误报 corrupt-archive。
            if _has_magic(path, b"\x28\xb5\x2f\xfd"):
                return
            self._add_path_finding(path, "corrupt-archive")
            return
        count = 0
        with archive:
            for member in archive:
                if count >= ARCHIVE_MAX_ENTRIES or self._budget_exhausted():
                    self.truncated = True
                    break
                count += 1
                name = member.name
                if _unsafe_member(name):
                    self.add(path, "Suspicious.ArchiveEscape", "high", "Suspicious", "heuristic",
                             PATH_MESSAGES["archive-escape"][self.lang], "archive-escape", name)
                    continue
                if member.issym() or member.islnk():
                    target = member.linkname or ""
                    if _unsafe_member(target):
                        self.add(path, "Suspicious.ArchiveSymlink", "medium", "Suspicious", "heuristic",
                                 PATH_MESSAGES["archive-symlink"][self.lang], "archive-symlink", name)
                    continue
                if not member.isfile():
                    continue
                entry_ext = _file_ext(name)
                if entry_ext not in HASH_EXTS and entry_ext not in SCRIPT_EXTS:
                    continue
                try:
                    handle = archive.extractfile(member)
                    data = handle.read(ENTRY_MAX_BYTES) if handle else b""
                except Exception:
                    continue
                self._scan_blob(data, path, "%s!%s" % (path, name), entry_ext)

    def _scan_deb(self, path):
        try:
            handle = open(str(path), "rb")
        except OSError:
            return
        with handle:
            if handle.read(8) != b"!<arch>\n":
                self._add_path_finding(path, "corrupt-archive")
                return
            while True:
                header = handle.read(60)
                if not header:
                    break
                if len(header) != 60 or header[58:60] != b"`\n":
                    self._add_path_finding(path, "corrupt-archive")
                    return
                name = header[0:16].decode("ascii", "ignore").strip().rstrip("/")
                try:
                    size = int(header[48:58].decode("ascii", "ignore").strip() or "0")
                except ValueError:
                    self._add_path_finding(path, "corrupt-archive")
                    return
                if size < 0:
                    self._add_path_finding(path, "corrupt-archive")
                    return
                start = handle.tell()
                if name.startswith("data.tar") or name.startswith("control.tar"):
                    label = "data.tar" if name.startswith("data.tar") else "control.tar"
                    try:
                        self._scan_tar_fileobj(path, _MemberReader(handle, size), label)
                    except Exception:
                        pass
                # 无论成员是否扫描，都把游标移到下一个 ar 头（成员按 2 字节对齐）。
                handle.seek(start + size + (size % 2), os.SEEK_SET)

    def _scan_tar_fileobj(self, path, fileobj, label):
        try:
            archive = tarfile.open(fileobj=fileobj, mode="r:*")
        except Exception:
            return
        count = 0
        with archive:
            for member in archive:
                if count >= ARCHIVE_MAX_ENTRIES or self._budget_exhausted():
                    break
                count += 1
                name = member.name
                if _unsafe_member(name):
                    self.add(path, "Suspicious.ArchiveEscape", "high", "Suspicious", "heuristic",
                             PATH_MESSAGES["archive-escape"][self.lang], "archive-escape", "%s!%s" % (label, name))
                    continue
                if not member.isfile():
                    continue
                entry_ext = _file_ext(name)
                if entry_ext not in HASH_EXTS and entry_ext not in SCRIPT_EXTS:
                    continue
                try:
                    handle = archive.extractfile(member)
                    blob = handle.read(ENTRY_MAX_BYTES) if handle else b""
                except Exception:
                    continue
                self._scan_blob(blob, path, "%s!%s!%s" % (path, label, name), entry_ext)

    def _scan_appimage(self, path, blob):
        # AppImage 主体是 SquashFS，纯 Python 不便解包：对头部与尾部做特征扫描。
        self._scan_blob(blob, path, str(path), ".appimage")
        try:
            size = Path(path).stat().st_size
            if size > 1024 * 1024:
                with open(path, "rb") as handle:
                    handle.seek(max(0, size - 1024 * 1024))
                    tail = handle.read(1024 * 1024)
                self._scan_blob(tail, path, str(path), ".appimage")
        except OSError:
            pass

    def _scan_rpm(self, path, blob):
        self._scan_blob(blob, path, str(path), ".rpm")
        try:
            size = Path(path).stat().st_size
            if size > 1024 * 1024:
                with open(path, "rb") as handle:
                    handle.seek(max(0, size - 1024 * 1024))
                    tail = handle.read(1024 * 1024)
                self._scan_blob(tail, path, str(path), ".rpm")
        except OSError:
            pass

    # ── 联网威胁情报 ────────────────────────────────────
    def _maybe_online(self, path, sha, ext):
        if sha in self.online_seen:
            return
        # 先使用本地在线判定缓存：深度查杀过一次后，断网/关闭联网也应命中同一文件。
        cached = self.db.get("online_cache", {}).get(sha)
        if cached:
            self.online_seen.add(sha)
            if cached.get("verdict") == "malicious":
                self.add(path, cached.get("threat") or "ThreatIntel.OTX", "high", "ThreatIntel",
                         "online", cached.get("detail") or "Threat intelligence match", "online-cache", sha=sha)
            return
        if not self.online or self.max_online <= 0:
            return
        if ext not in EXEC_EXTS and ext not in SCRIPT_EXTS and not self._file_flagged(path):
            return
        if len(self.online_candidates) >= self.max_online:
            return
        self.online_seen.add(sha)
        self.online_candidates.append((str(path), sha))

    def resolve_online(self):
        if not self.online_candidates:
            return
        results = {}
        with ThreadPoolExecutor(max_workers=min(4, len(self.online_candidates))) as pool:
            futures = {pool.submit(self._query_online, sha): (path, sha) for path, sha in self.online_candidates}
            for future in as_completed(futures):
                path, sha = futures[future]
                try:
                    verdict, detail = future.result()
                except Exception as exc:
                    verdict, detail = "error", str(exc)
                self.online_used += 1
                if verdict == "error":
                    self.online_errors.append(detail[:160])
                    continue
                results[sha] = {"verdict": verdict, "detail": detail, "checked_at": _now(),
                                "source": "OTX"}
                if verdict == "malicious":
                    self.online_hits += 1
                    self.add(path, "ThreatIntel.OTX", "high", "ThreatIntel", "online",
                             detail or "Threat intelligence match", "online-otx", sha=sha)
        if results:
            self._save_online_cache(results)

    def _query_online(self, sha):
        key = os.environ.get("ZC_AV_INTEL_KEY", "").strip()
        if key:
            verdict = self._query_bazaar(sha, key)
            if verdict:
                return verdict
        return self._query_otx(sha)

    def _query_otx(self, sha):
        url = OTX_ENDPOINT.format(hash=sha)
        request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        try:
            with urllib.request.urlopen(request, timeout=4.5) as response:
                payload = json.loads(response.read().decode("utf-8", "ignore"))
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                return "clean", ""
            return "error", "OTX HTTP %s" % exc.code
        except Exception as exc:
            return "error", str(exc)
        pulses = ((payload or {}).get("pulse_info") or {}).get("pulses") or []
        count = int(((payload or {}).get("pulse_info") or {}).get("count") or 0)
        if count <= 0:
            return "clean", ""
        names = []
        for pulse in pulses[:3]:
            name = str(pulse.get("name") or "").strip()
            if name and name not in names:
                names.append(name)
        detail = "AlienVault OTX · " + (" / ".join(names) if names else "%d pulse(s)" % count)
        return "malicious", detail

    def _query_bazaar(self, sha, key):
        payload = urllib.parse.urlencode({"query": "get_info", "hash": sha}).encode("utf-8")
        request = urllib.request.Request(
            BAZAAR_ENDPOINT, data=payload,
            headers={"User-Agent": USER_AGENT, "Auth-Key": key,
                     "Content-Type": "application/x-www-form-urlencoded"})
        try:
            with urllib.request.urlopen(request, timeout=4.5) as response:
                data = json.loads(response.read().decode("utf-8", "ignore"))
        except Exception:
            return None
        if str((data or {}).get("query_status")) != "ok":
            return None
        info = ((data or {}).get("data") or [{}])[0] or {}
        signature = str(info.get("signature") or "MalwareBazaar sample")
        tags = info.get("tags") or []
        detail = "MalwareBazaar · " + signature
        if tags:
            detail += " (" + ", ".join(str(tag) for tag in tags[:4]) + ")"
        return "malicious", detail

    def _save_online_cache(self, results):
        intel = load_intel()
        cache = intel.setdefault("online_cache", {})
        if not isinstance(cache, dict):
            cache = {}
            intel["online_cache"] = cache
        cache.update(results)
        # 只保留最近 2000 条，避免状态文件无限增长
        if len(cache) > 2000:
            ordered = sorted(cache.items(), key=lambda kv: str(kv[1].get("checked_at") or ""), reverse=True)
            intel["online_cache"] = dict(ordered[:2000])
        intel["version"] = intel.get("version") or load_baseline().get("version") or "0"
        intel["updated_at"] = intel.get("updated_at") or _now()
        try:
            _write_json(_intel_path(), intel)
        except OSError:
            pass


# ─────────────────────────────────────────────────────────────
# 顶层 API：扫描
# ─────────────────────────────────────────────────────────────
def _unique_targets(targets):
    out = []
    for item in targets or []:
        text = str(item or "").strip()
        if text and text not in out:
            out.append(text)
    return out


def default_targets():
    """未指定路径时使用与 zcsecurity.py 一致的应用目录；可用环境变量覆盖。"""
    env = os.environ.get("ZC_AV_SCAN_ROOTS") or os.environ.get("ZC_APP_SCAN_ROOTS")
    roots = []
    if env:
        roots = [p for p in env.split(os.pathsep) if p.strip()]
    if not roots:
        if platform.system() == "Windows":
            base = Path(os.environ.get("LOCALAPPDATA") or (Path.home() / "AppData" / "Local"))
            roots = [str(base / "zcarplay" / "apps"), str(base / "zcarplay" / "appdata")]
        else:
            share = Path(os.environ.get("XDG_DATA_HOME") or (Path.home() / ".local" / "share"))
            cache = Path(os.environ.get("XDG_CACHE_HOME") or (Path.home() / ".cache"))
            roots = [str(share / "zcarplay" / "apps"),
                     str(share / "zcarplay" / "appdata"),
                     str(cache / "zcarplay")]
    return [p for p in roots if Path(p).exists()]


def _db_summary(db):
    return {
        "version": db["version"],
        "updated_at": db["updated_at"],
        "signatures": len(db["samples"]),
        "rules": len(db["rules"]),
        "sources": list(db["sources"]),
    }


def scan_paths(targets=None, mode="quick", lang="zh", online=True, record=True):
    """两种模式的统一入口。

    targets 为 None 时扫描默认应用目录；传空列表表示明确没有目标。
    """
    lang = "en" if lang == "en" else "zh"
    if targets is None:
        resolved = default_targets()
    else:
        if isinstance(targets, (str, bytes, Path)):
            targets = [targets]
        resolved = _unique_targets(targets)

    scanner = Scanner(mode=mode, lang=lang, online=online)
    started = time.time()
    errors = []
    for target in resolved:
        try:
            scanner.scan_target(target)
        except Exception as exc:  # noqa: BLE001 - 单个目标失败不应中断整次扫描
            errors.append("%s: %s" % (target, exc))
    scanner.resolve_online()
    duration_ms = int(max(0.0, time.time() - started) * 1000)

    threats = list(scanner.threats)
    clean = not threats
    if not resolved:
        message = _msg("no-targets", lang)
    elif clean:
        message = _msg("clean", lang)
    else:
        message = _msg("infected", lang, n=len(threats))

    result = {
        "ok": True,
        "engine": ENGINE_NAME,
        "engine_version": ENGINE_VERSION,
        "mode": scanner.mode,
        "clean": clean,
        "threats": threats,
        "scanned_files": scanner.scanned_files,
        "scanned_bytes": scanner.scanned_bytes,
        "duration_ms": duration_ms,
        "targets": resolved,
        "truncated": scanner.truncated,
        "errors": errors[:3],
        "online": {
            "provider": "AlienVault OTX",
            "enabled": bool(scanner.online),
            "queries": scanner.online_used,
            "hits": scanner.online_hits,
            "cached": len(scanner.db.get("online_cache") or {}),
            "errors": scanner.online_errors[:3],
        },
        "database": _db_summary(scanner.db),
        "message": message,
        "time": _now(),
    }
    if record:
        record_history(result)
    return result


# ─────────────────────────────────────────────────────────────
# 病毒库更新
# ─────────────────────────────────────────────────────────────
def _intel_source(url=None):
    url = str(url or "").strip() or os.environ.get("ZC_AV_INTEL_URL", "").strip()
    if url:
        # 显式关闭在线更新时，保持纯本地特征库
        return "" if url.lower() in ("off", "none", "local", "0") else url
    # M-04：策略服务地址只作为开发期覆盖，必须显式开启覆盖开关。
    base = _env_override("ZC_SECURITY_POLICY_URL") or "https://zaiyi.dpdns.org"
    return base.rstrip("/") + "/v1/av/signatures"


def _intel_audit(decision, code, source):
    """情报更新拒绝时写入安全审计；导入失败不影响返回结果。"""
    try:
        import zcsecurity
        zcsecurity._audit({"action": "av-update", "decision": decision,
                           "code": code, "source": str(source or "")[:200]})
    except Exception:  # noqa: BLE001 - 审计失败不应改变拒绝语义
        pass


def _verify_intel_envelope(envelope):
    """校验 Ed25519 签名信封，成功返回内部 payload，否则返回 None。"""
    if not isinstance(envelope, dict):
        return None
    payload = envelope.get("payload")
    if not isinstance(payload, dict):
        return None
    key_id = str(envelope.get("key_id") or "")
    signature = str(envelope.get("sig") or "")
    if not key_id or not signature:
        return None
    try:
        import zcsecurity
        key = zcsecurity.load_trust_key()
        if not key or key_id != zcsecurity.fingerprint_of(key):
            return None
        raw_signature = base64.b64decode(signature, validate=True)
        if len(raw_signature) != 64:
            return None
        message = INTEL_DOMAIN + zcsecurity.canonical_json(payload)
        return payload if zcsecurity.ed25519_verify(key, raw_signature, message) else None
    except Exception:  # noqa: BLE001 - 任何解析/导入异常都视为校验失败
        return None


def update_intel(lang="zh", url=None):
    """从策略服务拉取增量特征并合并进 intel.json；失败时保留本地库。"""
    lang = "en" if lang == "en" else "zh"
    source = _intel_source(url)
    if not source:
        return {
            "ok": False,
            "code": "update-local",
            "message": _msg("update-local", lang),
            "database": engine_status(),
        }
    request = urllib.request.Request(source, headers={"Accept": "application/json",
                                                      "User-Agent": USER_AGENT})
    try:
        with urllib.request.urlopen(request, timeout=8) as response:
            payload = json.loads(response.read().decode("utf-8", "ignore"))
    except Exception as exc:  # noqa: BLE001 - 网络/解析失败统一降级
        return {
            "ok": False,
            "code": "update-failed",
            "message": _msg("update-failed", lang),
            "detail": str(exc)[:160],
            "source": source,
            "database": engine_status(),
        }
    envelope = payload
    if not isinstance(envelope, dict) or not isinstance(envelope.get("payload"), dict):
        # 无签名信封：拒绝合并并审计（M-03）。
        _intel_audit("rejected", "update-unsigned", source)
        return {
            "ok": False,
            "code": "update-unsigned",
            "message": _msg("update-unsigned", lang),
            "detail": "signed envelope required",
            "source": source,
            "database": engine_status(),
        }
    payload = _verify_intel_envelope(envelope)
    if payload is None:
        _intel_audit("rejected", "update-signature-invalid", source)
        return {
            "ok": False,
            "code": "update-signature-invalid",
            "message": _msg("update-signature-invalid", lang),
            "detail": "signature verification failed",
            "source": source,
            "database": engine_status(),
        }
    if not any(key in payload for key in ("samples", "rules", "apk_combos", "version")):
        return {
            "ok": False,
            "code": "update-failed",
            "message": _msg("update-failed", lang),
            "detail": "empty payload",
            "source": source,
            "database": engine_status(),
        }

    intel = load_intel()
    merged_samples = _normalize_samples(intel.get("samples"))
    added_samples = 0
    for sha, item in _normalize_samples(payload.get("samples")).items():
        if sha not in merged_samples:
            added_samples += 1
        merged_samples[sha] = item

    rules = _valid_rules(intel.get("rules"))
    seen_rules = set(rule["id"] for rule in rules)
    added_rules = 0
    for rule in _valid_rules(payload.get("rules")):
        if rule["id"] in seen_rules:
            continue
        seen_rules.add(rule["id"])
        rules.append(rule)
        added_rules += 1

    combos = [c for c in (intel.get("apk_combos") or []) if isinstance(c, dict)]
    combo_names = set(str(c.get("name") or "") for c in combos)
    added_combos = 0
    for combo in payload.get("apk_combos") or []:
        if not isinstance(combo, dict):
            continue
        name = str(combo.get("name") or "")
        if not name or name in combo_names:
            continue
        combo_names.add(name)
        combos.append(combo)
        added_combos += 1

    version = str(payload.get("version") or "").strip() or load_baseline().get("version") or "0"
    intel["samples"] = merged_samples
    intel["rules"] = rules
    intel["apk_combos"] = combos
    intel["version"] = version
    intel["updated_at"] = str(payload.get("updated_at") or _now())
    intel["source"] = source
    try:
        _write_json(_intel_path(), intel)
    except OSError as exc:
        return {
            "ok": False,
            "code": "update-failed",
            "message": _msg("update-failed", lang),
            "detail": str(exc)[:160],
            "source": source,
            "database": engine_status(),
        }

    _RULE_CACHE["stamp"] = None
    added = added_samples + added_rules + added_combos
    return {
        "ok": True,
        "code": "update-ok",
        "message": _msg("update-ok", lang, n=added),
        "added": {"samples": added_samples, "rules": added_rules, "apk_combos": added_combos},
        "version": version,
        "source": source,
        "database": engine_status(),
    }


# ─────────────────────────────────────────────────────────────
# 隔离区
# ─────────────────────────────────────────────────────────────
_QUARANTINE_ID = re.compile(r"^[0-9a-f]{12}$")


def _quarantine_id(qid):
    """隔离区 ID 只允许 12 位十六进制，防止 ../../ 之类的路径穿越。"""
    text = str(qid or "").strip()
    return text if _QUARANTINE_ID.match(text) else ""


def _quarantine_meta(qid):
    return _quarantine_dir() / (str(qid) + ".json")


def _quarantine_blob(qid):
    return _quarantine_dir() / (str(qid) + ".qtn")


def add_to_quarantine(path, threat="", detail="", severity="", lang="zh", sha=""):
    lang = "en" if lang == "en" else "zh"
    src = Path(str(path or "")).expanduser()
    # H-05：拒绝符号链接，只接受普通文件，并做 realpath 规范化。
    if os.path.islink(str(src)):
        return {"ok": False, "code": "symlink", "message": _msg("symlink", lang)}
    if not src.is_file():
        return {"ok": False, "code": "not-file", "message": _msg("not-file", lang)}
    try:
        src = Path(os.path.realpath(str(src)))
    except OSError:
        src = src.absolute()
    if _is_protected_path(src):
        return {"ok": False, "code": "protected", "message": _msg("protected", lang)}
    if not is_allowed_scan_target(src):
        return {"ok": False, "code": "outside-root", "message": _msg("outside-root", lang)}

    qid = uuid.uuid4().hex[:12]
    size = 0
    digest = str(sha or "")
    try:
        size = src.stat().st_size
        if not digest:
            digest = _sha256_file(src)
    except OSError:
        pass

    dest = _quarantine_blob(qid)
    try:
        shutil.move(str(src), str(dest))
    except (OSError, shutil.Error) as exc:
        try:
            shutil.copy2(str(src), str(dest))
            os.remove(str(src))
        except (OSError, shutil.Error):
            return {
                "ok": False,
                "code": "quarantine-failed",
                "message": _msg("quarantine-failed", lang, reason=str(exc)[:120]),
            }

    meta = {
        "id": qid,
        "original": str(src),
        "name": src.name,
        "threat": str(threat or "Malware"),
        "detail": str(detail or ""),
        "severity": str(severity or "high"),
        "size": size,
        "sha256": digest,
        "time": _now(),
    }
    try:
        _write_json(_quarantine_meta(qid), meta)
    except OSError as exc:
        # 元数据落盘失败就把文件放回原处，避免“文件消失但无记录”
        try:
            shutil.move(str(dest), str(src))
        except (OSError, shutil.Error):
            pass
        return {
            "ok": False,
            "code": "quarantine-failed",
            "message": _msg("quarantine-failed", lang, reason=str(exc)[:120]),
        }
    return {
        "ok": True,
        "code": "quarantine-ok",
        "id": qid,
        "entry": meta,
        "message": _msg("quarantine-ok", lang, name=src.name),
    }


def list_quarantine():
    items = []
    for meta_path in _quarantine_dir().glob("*.json"):
        data = _read_json(meta_path, {})
        if not isinstance(data, dict):
            continue
        qid = _quarantine_id(data.get("id"))
        if not qid:
            continue
        data["id"] = qid
        data["exists"] = _quarantine_blob(qid).exists()
        items.append(data)
    items.sort(key=lambda entry: str(entry.get("time") or ""), reverse=True)
    return items


def restore_quarantine(qid, lang="zh"):
    lang = "en" if lang == "en" else "zh"
    qid = _quarantine_id(qid)
    meta = _read_json(_quarantine_meta(qid), {}) if qid else {}
    if not qid or not isinstance(meta, dict) or not meta.get("original"):
        return {"ok": False, "code": "quarantine-missing", "message": _msg("quarantine-missing", lang)}
    blob = _quarantine_blob(qid)
    # 隔离区载荷本身被替换成符号链接时拒绝恢复。
    if os.path.islink(str(blob)) or not blob.is_file():
        return {
            "ok": False,
            "code": "restore-failed",
            "message": _msg("restore-failed", lang, reason="missing payload" if lang == "en" else "隔离文件缺失"),
        }
    raw_dest = Path(str(meta["original"]))
    if not raw_dest.is_absolute():
        return {
            "ok": False,
            "code": "restore-failed",
            "message": _msg("restore-failed", lang, reason="invalid target" if lang == "en" else "目标路径非法"),
        }
    if os.path.islink(str(raw_dest)):
        return {
            "ok": False,
            "code": "restore-failed",
            "message": _msg("restore-failed", lang, reason="symlink target" if lang == "en" else "目标为符号链接"),
        }
    # 不盲信隔离元数据：恢复前重新校验受保护路径与允许的扫描根。
    try:
        dest = Path(os.path.realpath(str(raw_dest)))
    except OSError:
        dest = raw_dest
    if _is_protected_path(dest):
        return {
            "ok": False,
            "code": "restore-failed",
            "message": _msg("restore-failed", lang, reason="protected path" if lang == "en" else "目标路径受保护"),
        }
    if not is_allowed_scan_target(dest):
        return {
            "ok": False,
            "code": "restore-failed",
            "message": _msg("restore-failed", lang,
                            reason="outside scan root" if lang == "en" else "目标不在允许的扫描目录内"),
        }
    if dest.exists():
        return {
            "ok": False,
            "code": "restore-failed",
            "message": _msg("restore-failed", lang,
                            reason="target exists" if lang == "en" else "原位置已有同名文件"),
        }
    try:
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(str(blob), str(dest))
        os.remove(str(_quarantine_meta(qid)))
    except (OSError, shutil.Error) as exc:
        return {
            "ok": False,
            "code": "restore-failed",
            "message": _msg("restore-failed", lang, reason=str(exc)[:120]),
        }
    name = str(meta.get("name") or dest.name)
    return {
        "ok": True,
        "code": "restore-ok",
        "id": qid,
        "path": str(dest),
        "message": _msg("restore-ok", lang, name=name),
    }


def delete_quarantine(qid, lang="zh"):
    lang = "en" if lang == "en" else "zh"
    qid = _quarantine_id(qid)
    if not qid:
        return {"ok": False, "code": "quarantine-missing", "message": _msg("quarantine-missing", lang)}
    meta_path = _quarantine_meta(qid)
    blob = _quarantine_blob(qid)
    if not meta_path.exists() and not blob.exists():
        return {"ok": False, "code": "quarantine-missing", "message": _msg("quarantine-missing", lang)}
    try:
        if blob.exists():
            os.remove(str(blob))
        if meta_path.exists():
            os.remove(str(meta_path))
    except OSError as exc:
        return {
            "ok": False,
            "code": "delete-failed",
            "message": _msg("delete-failed", lang, reason=str(exc)[:120]),
        }
    return {"ok": True, "code": "delete-ok", "id": qid, "message": _msg("delete-ok", lang)}


# ─────────────────────────────────────────────────────────────
# 扫描历史
# ─────────────────────────────────────────────────────────────
def record_history(result):
    if not isinstance(result, dict):
        return
    threats = result.get("threats") or []
    entry = {
        "time": result.get("time") or _now(),
        "mode": result.get("mode") or "quick",
        "clean": bool(result.get("clean")),
        "threats": len(threats),
        "scanned": int(result.get("scanned_files") or 0),
        "bytes": int(result.get("scanned_bytes") or 0),
        "duration_ms": int(result.get("duration_ms") or 0),
        "targets": [str(t) for t in (result.get("targets") or [])[:3]],
        "names": [str(item.get("threat") or "") for item in threats[:5] if item.get("threat")],
        "online": bool((result.get("online") or {}).get("enabled")),
    }
    data = _read_json(_history_path(), {})
    items = data.get("items") if isinstance(data, dict) else []
    if not isinstance(items, list):
        items = []
    items.append(entry)
    try:
        _write_json(_history_path(), {"items": items[-50:]})
    except OSError:
        pass


def scan_history(limit=20):
    data = _read_json(_history_path(), {})
    items = data.get("items") if isinstance(data, dict) else []
    if not isinstance(items, list):
        return []
    try:
        count = max(1, min(50, int(limit)))
    except (TypeError, ValueError):
        count = 20
    return list(reversed(items[-count:]))


# ─────────────────────────────────────────────────────────────
# CLI
# ─────────────────────────────────────────────────────────────
def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    parser = argparse.ArgumentParser(description="ZaiyiAV 载异自研防病毒引擎")
    parser.add_argument("action", nargs="?", default="status",
                        choices=["status", "scan", "update", "history",
                                 "quarantine-list", "quarantine-add",
                                 "quarantine-restore", "quarantine-delete"])
    parser.add_argument("target", nargs="?", default="")
    parser.add_argument("--mode", default="quick", choices=["quick", "deep"])
    parser.add_argument("--lang", default="zh")
    parser.add_argument("--offline", action="store_true")
    parser.add_argument("--limit", type=int, default=20)
    parser.add_argument("--threat", default="")
    parser.add_argument("--severity", default="")
    parser.add_argument("--url", default="")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)

    if args.action == "status":
        result = dict(engine_status(), ok=True, message=ENGINE_NAME)
    elif args.action == "scan":
        targets = [args.target] if args.target else None
        result = scan_paths(targets, mode=args.mode, lang=args.lang, online=not args.offline)
    elif args.action == "update":
        result = update_intel(lang=args.lang, url=args.url or None)
    elif args.action == "history":
        result = {"ok": True, "items": scan_history(args.limit)}
    elif args.action == "quarantine-list":
        result = {"ok": True, "items": list_quarantine()}
    elif args.action == "quarantine-add":
        result = add_to_quarantine(args.target, threat=args.threat, severity=args.severity,
                                   lang=args.lang)
    elif args.action == "quarantine-restore":
        result = restore_quarantine(args.target, lang=args.lang)
    else:
        result = delete_quarantine(args.target, lang=args.lang)

    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True))
    else:
        print(result.get("message") or "ok")
        if result.get("code"):
            print("code: %s" % result["code"])
        print(json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True))
    if not result.get("ok", True):
        return 1
    if args.action == "scan" and not result.get("clean", True):
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())


