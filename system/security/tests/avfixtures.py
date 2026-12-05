"""ZaiyiAV 测试夹具：构造真实文件/压缩包/安装包与可控特征库。"""
from __future__ import annotations

import base64
import hashlib
import io
import json
import tarfile
import zipfile
from pathlib import Path

INTEL_TEST_SEED = b"zcav-intel-test-seed-v1"

MALWARE_TEXT = b"#!/bin/sh\necho start\nzaiyi-test-malware\necho done\n"
DEEP_ONLY_TEXT = b"#!/bin/sh\nzaiyi-deep-only\n"
HASH_PAYLOAD = b"ZAIYI-HASH-ONLY-PAYLOAD\n" * 4
ONLINE_PAYLOAD = b"ZAIYI-ONLINE-ONLY-PAYLOAD\n" * 4
CLEAN_TEXT = b"#!/bin/sh\necho hello\n"


def sha256_bytes(blob: bytes) -> str:
    return hashlib.sha256(blob).hexdigest()


def _ed_encode(point) -> bytes:
    x, y = point
    blob = bytearray(y.to_bytes(32, "little"))
    blob[31] |= (x & 1) << 7
    return bytes(blob)


def ed25519_keypair(seed: bytes = INTEL_TEST_SEED):
    """用纯 Python 生成测试用 Ed25519 密钥对（与 zcsecurity 回退实现同源）。"""
    import zcsecurity as zs
    digest = hashlib.sha512(seed).digest()
    scalar = int.from_bytes(digest[:32], "little")
    scalar &= (1 << 254) - 8
    scalar |= 1 << 254
    public = _ed_encode(zs._ed_mul(zs._BASE, scalar))
    return public, (scalar, digest[32:], public)


def sign_intel_envelope(payload: dict, seed: bytes = INTEL_TEST_SEED) -> dict:
    """构造 update_intel 所需的签名信封。"""
    import zcsecurity as zs
    import zcav
    public, (scalar, prefix, encoded_public) = ed25519_keypair(seed)
    message = zcav.INTEL_DOMAIN + zs.canonical_json(payload)
    nonce = int.from_bytes(hashlib.sha512(prefix + message).digest(), "little") % zs._L
    r_point = _ed_encode(zs._ed_mul(zs._BASE, nonce))
    challenge = int.from_bytes(
        hashlib.sha512(r_point + encoded_public + message).digest(), "little"
    ) % zs._L
    signature = r_point + ((nonce + challenge * scalar) % zs._L).to_bytes(32, "little")
    return {
        "schema": 1,
        "key_id": zs.fingerprint_of(public),
        "payload": payload,
        "sig": base64.b64encode(signature).decode("ascii"),
    }


def ed25519_sign(message: bytes, seed: bytes = INTEL_TEST_SEED):
    """对任意消息签名，返回 (public, signature)。"""
    import zcsecurity as zs
    public, (scalar, prefix, encoded_public) = ed25519_keypair(seed)
    nonce = int.from_bytes(hashlib.sha512(prefix + message).digest(), "little") % zs._L
    r_point = _ed_encode(zs._ed_mul(zs._BASE, nonce))
    challenge = int.from_bytes(
        hashlib.sha512(r_point + encoded_public + message).digest(), "little"
    ) % zs._L
    signature = r_point + ((nonce + challenge * scalar) % zs._L).to_bytes(32, "little")
    return public, signature


def write_trust(path, public: bytes):
    Path(path).write_text(public.hex() + "\n", encoding="utf-8")
    return Path(path)


def default_rules() -> list[dict]:
    return [
        {
            "id": "Test.Literal",
            "name": "Test Literal",
            "kind": "literal",
            "patterns": ["zaiyi-test-malware"],
            "severity": "high",
            "modes": ["quick", "deep"],
            "family": "Test",
            "desc": {"zh": "测试字面量特征", "en": "Test literal signature"},
        },
        {
            "id": "Test.DeepOnly",
            "name": "Test Deep Only",
            "kind": "literal",
            "patterns": ["zaiyi-deep-only"],
            "severity": "high",
            "modes": ["deep"],
            "family": "Test",
            "desc": {"zh": "仅深度模式特征", "en": "Deep-mode only signature"},
        },
        {
            "id": "Test.Php",
            "name": "Test PHP Webshell",
            "kind": "regex",
            "patterns": [r"eval\s*\(\s*\$_POST"],
            "extensions": [".php"],
            "severity": "high",
            "modes": ["quick", "deep"],
            "family": "Test",
            "desc": {"zh": "测试 PHP 规则", "en": "Test PHP rule"},
        },
        {
            "id": "Test.Macro",
            "name": "Test Office Macro",
            "kind": "utf16",
            "patterns": ["AutoOpen"],
            "extensions": [".docm"],
            "severity": "high",
            "modes": ["deep"],
            "family": "Test",
            "desc": {"zh": "测试 UTF-16 规则", "en": "Test UTF-16 rule"},
        },
        {
            "id": "Test.Extless",
            "name": "Test Extensionless",
            "kind": "literal",
            "patterns": ["zaiyi-extless"],
            "extensions": [""],
            "severity": "medium",
            "modes": ["quick", "deep"],
            "family": "Test",
            "desc": {"zh": "测试无扩展名规则", "en": "Test extensionless rule"},
        },
    ]


def write_baseline(path, rules=None, samples=None, combos=None, version="test-2026.1") -> Path:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    data = {
        "schema": 1,
        "product": "ZaiyiAV",
        "version": version,
        "updated_at": "2026-01-01T00:00:00+00:00",
        "samples": samples if samples is not None else [
            {
                "sha256": sha256_bytes(HASH_PAYLOAD),
                "name": "Test.HashOnly",
                "severity": "high",
                "family": "Test",
            }
        ],
        "apk_combos": combos or [],
        "rules": default_rules() if rules is None else rules,
    }
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    return path


def tar_gz_bytes(entries: dict[str, bytes]) -> bytes:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tf:
        for name, data in entries.items():
            info = tarfile.TarInfo(name=name)
            info.size = len(data)
            info.mode = 0o644
            tf.addfile(info, io.BytesIO(data))
    return buf.getvalue()


def write_file(path, data: bytes) -> Path:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return path


def make_zip(path, entries: dict[str, bytes], symlinks: dict[str, str] | None = None,
             modes: dict[str, int] | None = None) -> Path:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as zf:
        for name, data in entries.items():
            info = zipfile.ZipInfo(name)
            info.compress_type = zipfile.ZIP_DEFLATED
            if modes and name in modes:
                info.external_attr = modes[name] << 16
            zf.writestr(info, data)
        for name, target in (symlinks or {}).items():
            info = zipfile.ZipInfo(name)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.create_system = 3
            info.external_attr = (0o120777 << 16)
            zf.writestr(info, target)
    return path


def make_apk(path, permissions: list[str], extra: dict[str, bytes] | None = None) -> Path:
    manifest = ('<?xml version="1.0" encoding="utf-8"?><manifest>'
                + "".join('<uses-permission android:name="%s"/>' % p for p in permissions)
                + "</manifest>").encode("utf-16-le")
    entries = {"AndroidManifest.xml": manifest}
    entries.update(extra or {})
    return make_zip(path, entries)


def make_tar_gz(path, entries: dict[str, bytes]) -> Path:
    return write_file(path, tar_gz_bytes(entries))


def _ar_member(name: str, data: bytes) -> bytes:
    header = (name.ljust(16)
              + "0".ljust(12)
              + "0".ljust(6)
              + "0".ljust(6)
              + "100644".ljust(8)
              + str(len(data)).ljust(10)
              + "`\n").encode("ascii")
    assert len(header) == 60, len(header)
    padding = b"\n" if len(data) % 2 else b""
    return header + data + padding


def make_deb(path, payload: bytes = MALWARE_TEXT,
             payload_name: str = "data/usr/bin/app.sh") -> Path:
    control = tar_gz_bytes({"control": b"Package: test\ntitle: Test\n"})
    data = tar_gz_bytes({payload_name: payload})
    blob = (b"!<arch>\n"
            + _ar_member("debian-binary", b"2.0\n")
            + _ar_member("control.tar.gz", control)
            + _ar_member("data.tar.gz", data))
    return write_file(path, blob)


def make_rpm(path, payload: bytes = MALWARE_TEXT) -> Path:
    # 真实 RPM 以 ed ab ee db 开头，测试只关心头部/尾部与规则扫描路径。
    blob = b"\xed\xab\xee\xdb" + b"\x00" * 128 + payload + b"\x00" * 64
    return write_file(path, blob)


def make_appimage(path, payload: bytes = MALWARE_TEXT) -> Path:
    blob = b"\x7fELF" + b"\x00" * 128 + payload + b"\x00" * 64
    return write_file(path, blob)
