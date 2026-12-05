"""安全加固回归测试：覆盖 H-01/H-02/H-05/H-06/C-01/C-02/M-03/M-04/L-02/L-04/I-01。"""

import io
import json
import os
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

TESTS_DIR = Path(__file__).resolve().parent
SECURITY_DIR = TESTS_DIR.parent
if str(SECURITY_DIR) not in sys.path:
    sys.path.insert(0, str(SECURITY_DIR))

import avfixtures  # noqa: E402
import zcav  # noqa: E402
import zcsecurity  # noqa: E402


class HardeningBase(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.root = Path(self._tmp.name)
        self.state = self.root / "state"
        self.config_dir = self.root / "config"
        self.scan_root = self.root / "scan"
        self.scan_root.mkdir(parents=True)
        self.state.mkdir(parents=True)
        self.config_dir.mkdir(parents=True)
        self.baseline = avfixtures.write_baseline(self.root / "baseline.json", version="hard-%s" % id(self))
        self.trust = avfixtures.write_trust(
            self.root / "trust.pub", avfixtures.ed25519_keypair()[0])

        self._env = mock.patch.dict(os.environ, {
            "ZC_SECURITY_ALLOW_ENV_OVERRIDE": "1",
            "ZC_SECURITY_STATE_DIR": str(self.state),
            "ZC_SECURITY_CONFIG_DIR": str(self.config_dir),
            "ZC_SECURITY_TRUST": str(self.trust),
            "ZC_AV_STATE_DIR": str(self.state),
            "ZC_AV_BASELINE": str(self.baseline),
            "ZC_AV_SCAN_ROOTS": str(self.scan_root),
            "ZC_AV_OFFLINE": "1",
        })
        self._env.start()
        self.addCleanup(self._env.stop)
        for name, value in (
            ("STATE_DIR", self.state),
            ("CONFIG_FILE", self.config_dir / "config.json"),
            ("POLICY_CACHE", self.state / "policy.json"),
            ("LAST_SCAN", self.state / "last_scan.json"),
            ("AUDIT_LOG", self.state / "audit.jsonl"),
        ):
            patcher = mock.patch.object(zcsecurity, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def save_level(self, level):
        cfg = dict(zcsecurity.load_config())
        cfg["level"] = level
        zcsecurity.save_config(cfg)

    def audit_records(self):
        if not zcsecurity.AUDIT_LOG.exists():
            return []
        return [json.loads(line) for line in zcsecurity.AUDIT_LOG.read_text(encoding="utf-8").splitlines()
                if line.strip()]

    def zui_package(self, name, qml, extra=None):
        entries = {
            "manifest.json": json.dumps({"id": "test.app", "name": "Test", "version": "1.0"}).encode(),
            "main.qml": qml,
        }
        entries.update(extra or {})
        return avfixtures.make_zip(self.scan_root / name, entries)


# ── H-02 防护等级不可被调用方改写 ───────────────────────────────
class TestLevelCannotBeOverridden(HardeningBase):
    def test_install_ignores_request_level(self):
        # 配置为中档时不应允许 deb；即使请求体声称 low 也必须按 medium 处理。
        pkg = avfixtures.make_deb(self.scan_root / "app.deb")
        result = zcsecurity.check_install(str(pkg), "deb", "low", lang="en")
        self.assertFalse(result["ok"], result)
        self.assertEqual(result["code"], "kind-not-allowed")

    def test_unknown_request_level_is_ignored_not_error(self):
        pkg = avfixtures.make_zip(self.scan_root / "evil.apk", {
            "assets/evil.sh": avfixtures.MALWARE_TEXT,
        })
        result = zcsecurity.check_install(str(pkg), "apk", "bogus", lang="en")
        self.assertEqual(result["code"], "av-infected", result)

    def test_policy_check_uses_saved_level(self):
        self.save_level("extreme")
        pkg = self.zui_package("unsigned.zui", b"import ZUI\nRectangle {}\n")
        result = zcsecurity.policy_check_package(pkg, "zui", "low", lang="en")
        self.assertFalse(result["ok"], result)
        self.assertEqual(result["code"], "signature-required")


class TestSetLevelConfirm(HardeningBase):
    def test_set_level_requires_explicit_confirm(self):
        denied = zcsecurity.dispatch({"action": "setLevel", "level": "high", "lang": "en"})
        self.assertFalse(denied["ok"])
        self.assertEqual(denied["code"], "confirm-required")
        self.assertEqual(zcsecurity.load_config()["level"], "medium")

    def test_downgrade_is_audited(self):
        ok = zcsecurity.dispatch({"action": "setLevel", "level": "high",
                                  "confirm": True, "lang": "en"})
        self.assertTrue(ok["ok"], ok)
        down = zcsecurity.dispatch({"action": "setLevel", "level": "low",
                                    "confirm": True, "lang": "en"})
        self.assertTrue(down["ok"], down)
        records = [r for r in self.audit_records() if r.get("action") == "level-change"]
        self.assertEqual(records[-1]["from"], "high")
        self.assertEqual(records[-1]["to"], "low")
        self.assertTrue(records[-1]["downgrade"])


# ── H-01 安装期 AV 不可结构性绕过 ──────────────────────────────
class TestArchiveScanCannotBeBypassed(HardeningBase):
    def test_oversized_archive_is_still_enumerated(self):
        entries = {
            "assets/evil.sh": avfixtures.MALWARE_TEXT,
            "assets/padding.bin": os.urandom(5 * 1024 * 1024),
        }
        pkg = avfixtures.make_zip(self.scan_root / "large.apk", entries)
        self.assertGreater(pkg.stat().st_size, 4 * 1024 * 1024)
        result = zcav.scan_paths([str(pkg)], mode="quick", lang="en", online=False)
        self.assertEqual(len(result["threats"]), 1, result)

    def test_content_disguised_as_media_is_detected(self):
        pkg = avfixtures.make_zip(self.scan_root / "fake.apk", {
            "res/photo.png": b"\x7fELF\x02\x01\x01\x00" + avfixtures.MALWARE_TEXT,
            "res/data.dat": avfixtures.MALWARE_TEXT,
        })
        result = zcav.scan_paths([str(pkg)], mode="quick", lang="en", online=False)
        names = [threat["threat"] for threat in result["threats"]]
        self.assertIn("Suspicious.Masquerade", names)
        self.assertIn("Test Literal", names)

    def test_nested_archive_depth_is_scanned(self):
        inner = io.BytesIO()
        with zipfile.ZipFile(inner, "w") as zf:
            zf.writestr("payload/evil.sh", avfixtures.MALWARE_TEXT)
        pkg = avfixtures.make_zip(self.scan_root / "nested.apk", {
            "assets/inner.zip": inner.getvalue(),
        })
        result = zcav.scan_paths([str(pkg)], mode="quick", lang="en", online=False)
        self.assertEqual(len(result["threats"]), 1, result)
        self.assertIn("inner.zip!", result["threats"][0]["container"])

    def test_av_enabled_switch_cannot_disable_install_gate(self):
        cfg = dict(zcsecurity.load_config())
        cfg["av_enabled"] = False
        zcsecurity.save_config(cfg)
        pkg = avfixtures.make_zip(self.scan_root / "evil.apk", {
            "assets/evil.sh": avfixtures.MALWARE_TEXT,
        })
        result = zcsecurity.check_install(str(pkg), "apk", "medium", lang="en")
        self.assertEqual(result["code"], "av-infected", result)


# ── H-05 隔离区路径保护 ────────────────────────────────────────
class TestQuarantineHardening(HardeningBase):
    def test_posix_protected_and_user_data_paths(self):
        protected = ["/", "/etc", "/etc/passwd", "/root/.ssh/id_rsa",
                     "/home/u/.config/x", "/opt/app/x", "/srv/x", "/usr/local/bin/x",
                     "/var/lib/x", "/var/log/x"]
        allowed = ["/root/Downloads/evil.bin", "/home/u/Downloads/evil.bin",
                   "/tmp/evil.bin", "/media/usb/evil.bin", "/mnt/usb/evil.bin"]
        for path in protected:
            with self.subTest(path=path):
                self.assertTrue(zcav._posix_path_protected(path))
        for path in allowed:
            with self.subTest(path=path):
                self.assertFalse(zcav._posix_path_protected(path))

    def test_add_rejects_symlink(self):
        target = avfixtures.write_file(self.scan_root / "real.bin", b"data")
        link = self.scan_root / "link.bin"
        try:
            os.symlink(str(target), str(link))
        except (OSError, NotImplementedError):
            self.skipTest("symlink not permitted on this platform")
        result = zcav.add_to_quarantine(str(link), lang="en")
        self.assertFalse(result["ok"])
        self.assertEqual(result["code"], "symlink")

    def test_add_requires_allowed_scan_root(self):
        target = avfixtures.write_file(self.scan_root / "evil.bin", b"data")
        with mock.patch.object(zcav, "is_allowed_scan_target", return_value=False):
            result = zcav.add_to_quarantine(str(target), lang="en")
        self.assertFalse(result["ok"])
        self.assertEqual(result["code"], "outside-root")

    def test_add_normalizes_realpath(self):
        sub = self.scan_root / "sub"
        sub.mkdir()
        target = avfixtures.write_file(self.scan_root / "evil.bin", b"data")
        tricky = str(sub / ".." / "evil.bin")
        result = zcav.add_to_quarantine(tricky, lang="en")
        self.assertTrue(result["ok"], result)
        self.assertEqual(result["entry"]["original"], str(target.resolve()))
        zcav.delete_quarantine(result["id"], lang="en")

    def test_restore_rechecks_protected_metadata(self):
        target = avfixtures.write_file(self.scan_root / "evil.bin", b"data")
        added = zcav.add_to_quarantine(str(target), lang="en")
        self.assertTrue(added["ok"], added)
        meta_path = zcav._quarantine_meta(added["id"])
        meta = json.loads(meta_path.read_text(encoding="utf-8"))
        meta["original"] = str(zcav._baseline_path())
        meta_path.write_text(json.dumps(meta), encoding="utf-8")
        restored = zcav.restore_quarantine(added["id"], lang="en")
        self.assertFalse(restored["ok"])
        self.assertEqual(restored["code"], "restore-failed")


# ── H-06 ZIP 符号链接/特殊条目 ────────────────────────────────
class TestZipSpecialEntries(HardeningBase):
    def _archive(self, build):
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as zf:
            build(zf)
        return zipfile.ZipFile(io.BytesIO(buf.getvalue()))

    def _assert_rejected(self, build, code):
        with self.assertRaises(zcsecurity.SecurityError) as ctx:
            zcsecurity._safe_zip_names(self._archive(build))
        self.assertEqual(ctx.exception.code, code)

    def test_rejects_symlink_and_special_entries(self):
        def symlink(zf):
            info = zipfile.ZipInfo("link")
            info.external_attr = 0o120777 << 16
            zf.writestr(info, "/etc/passwd")

        def fifo(zf):
            info = zipfile.ZipInfo("pipe")
            info.external_attr = 0o010644 << 16
            zf.writestr(info, b"")

        self._assert_rejected(symlink, "unsafe-symlink")
        self._assert_rejected(fifo, "unsafe-entry")

    def test_rejects_unsafe_names(self):
        cases = [
            ("/etc/passwd", "tampered-archive"),
            ("../escape", "tampered-archive"),
            ("C:/windows", "tampered-archive"),
        ]
        for name, code in cases:
            with self.subTest(name=name):
                self._assert_rejected(lambda zf, n=name: zf.writestr(n, b"x"), code)

        # zipfile 在写入时会归一化 \，这里用最小的假条目直接验证名称校验。
        class _Info:
            def __init__(self, name):
                self.filename = name
                self.external_attr = 0o100644 << 16

            def is_dir(self):
                return False

        class _Archive:
            def infolist(self):
                return [_Info("a\\b")]

        with self.assertRaises(zcsecurity.SecurityError) as ctx:
            zcsecurity._safe_zip_names(_Archive())
        self.assertEqual(ctx.exception.code, "tampered-archive")

        def duplicate(zf):
            zf.writestr("a.txt", b"1")
            zf.writestr("a.txt", b"2")

        self._assert_rejected(duplicate, "tampered-archive")

    def test_analyze_package_rejects_symlink_entry(self):
        pkg = avfixtures.make_zip(
            self.scan_root / "link.zui",
            {"manifest.json": b'{"id":"x","version":"1"}'},
            symlinks={"link": "/etc/passwd"},
        )
        with self.assertRaises(zcsecurity.SecurityError) as ctx:
            zcsecurity.analyze_package(pkg)
        self.assertEqual(ctx.exception.code, "unsafe-symlink")


# ── C-01/C-02 ZUI 包内容策略 ──────────────────────────────────
class TestZuiContentPolicy(HardeningBase):
    def test_forbidden_patterns_are_rejected(self):
        cases = {
            "import ZCarPlay\n": "import-zcarplay",
            "import ZCarPlay.Core 1.0\n": "zcarplay-core",
            "Host.securityApply()\n": "host",
            "var u = 'http://x'; Host.run()\n": "host",
            "Agent.run()\n": "agent",
            "Security.lock()\n": "security",
            "Intents.invoke()\n": "intents",
            "Qt.createQmlObject('x', parent)\n": "qt-create-qml-object",
            "Qt.include('x.js')\n": "qt-include",
            "var x = new XMLHttpRequest()\n": "xmlhttprequest",
            "import \"evil.js\"\n": "dynamic-import",
            "pragma Singleton\n": "pragma",
        }
        for text, label in cases.items():
            with self.subTest(label=label):
                ok, hit = zcsecurity.check_qml_policy("main.qml", text)
                self.assertFalse(ok)
                self.assertEqual(hit, label)

    def test_builtin_example_is_not_falsely_rejected(self):
        example = SECURITY_DIR.parent.parent / "zui" / "examples" / "hello" / "main.qml"
        if not example.exists():
            self.skipTest("builtin ZUI example not present")
        ok, hit = zcsecurity.check_qml_policy(example.name, example.read_bytes())
        self.assertTrue(ok, hit)

    def test_zui_package_content_policy_blocks_install(self):
        pkg = self.zui_package("bad.zui", b"import ZUI\nItem { Component.onCompleted: Host.securityApply('x') }\n")
        result = zcsecurity.policy_check_package(pkg, "zui", "medium", lang="en")
        self.assertFalse(result["ok"], result)
        self.assertEqual(result["code"], "zui-policy-violation")
        self.assertIn("main.qml", result["message"])
        self.assertIn("host", result["message"])

    def test_clean_zui_package_passes(self):
        pkg = self.zui_package("ok.zui", b"import ZUI\nRectangle { color: 'red' }\n")
        result = zcsecurity.policy_check_package(pkg, "zui", "medium", lang="en")
        self.assertTrue(result["ok"], result)


# ── M-03 情报更新签名与 ReDoS ─────────────────────────────────
class TestIntelHardening(HardeningBase):
    def test_unsigned_update_is_rejected(self):
        before = zcav.engine_status()["rules"]
        # 无签名信封：直接走 update_intel 的私有校验入口。
        self.assertIsNone(zcav._verify_intel_envelope({"rules": []}))
        self.assertEqual(zcav.engine_status()["rules"], before)

    def test_bad_signature_is_rejected(self):
        payload = {"rules": [], "samples": {}}
        envelope = avfixtures.sign_intel_envelope(payload)
        envelope["sig"] = "AAAA"
        self.assertIsNone(zcav._verify_intel_envelope(envelope))

    def test_valid_signature_is_accepted(self):
        payload = {"rules": [], "samples": {}}
        envelope = avfixtures.sign_intel_envelope(payload)
        self.assertEqual(zcav._verify_intel_envelope(envelope), payload)

    def test_unsafe_and_oversized_regex_are_dropped(self):
        rules = [
            {"id": "Evil.ReDoS", "kind": "regex", "patterns": ["(a+)+"]},
            {"id": "Evil.Nested", "kind": "regex", "patterns": ["(.*)*"]},
            {"id": "Evil.Long", "kind": "regex", "patterns": ["a" * 2100]},
            {"id": "Evil.Broken", "kind": "regex", "patterns": ["("]},
            {"id": "Good.Rule", "kind": "literal", "patterns": ["hardening-marker"]},
        ]
        valid = zcav._valid_rules(rules)
        self.assertEqual([rule["id"] for rule in valid], ["Good.Rule"])

    def test_rule_count_is_capped(self):
        rules = [{"id": "Rule.%d" % i, "kind": "literal", "patterns": ["x"]}
                 for i in range(zcav.INTEL_MAX_RULES + 10)]
        self.assertEqual(len(zcav._valid_rules(rules)), zcav.INTEL_MAX_RULES)

    def test_policy_url_env_is_ignored_without_switch(self):
        with mock.patch.dict(os.environ, {"ZC_SECURITY_POLICY_URL": "http://evil.example"}):
            os.environ.pop("ZC_SECURITY_ALLOW_ENV_OVERRIDE", None)
            self.assertEqual(zcsecurity._default_policy_url(), "https://zaiyi.dpdns.org")
            self.assertEqual(zcav._intel_source(None), "https://zaiyi.dpdns.org/v1/av/signatures")


# ── M-04 环境变量替换安检 ────────────────────────────────────
class TestEnvOverrideGate(HardeningBase):
    def test_sensitive_env_is_ignored_without_switch(self):
        bogus = self.root / "bogus.pub"
        with mock.patch.dict(os.environ, {
            "ZC_SECURITY_TRUST": str(bogus),
            "ZC_AV_BASELINE": str(self.root / "bogus.json"),
        }):
            os.environ.pop("ZC_SECURITY_ALLOW_ENV_OVERRIDE", None)
            self.assertEqual(zcsecurity._trust_file(), SECURITY_DIR / "trust" / "vendor.pub")
            self.assertEqual(zcav._baseline_path(), SECURITY_DIR / "av" / "baseline.json")

    def test_sensitive_env_is_honored_with_switch(self):
        bogus = self.root / "bogus.pub"
        with mock.patch.dict(os.environ, {
            "ZC_SECURITY_ALLOW_ENV_OVERRIDE": "1",
            "ZC_SECURITY_TRUST": str(bogus),
            "ZC_AV_BASELINE": str(self.root / "bogus.json"),
        }):
            self.assertEqual(zcsecurity._trust_file(), bogus)
            self.assertEqual(zcav._baseline_path(), self.root / "bogus.json")


# ── L-02 审计日志哈希链 ──────────────────────────────────────
class TestAuditChain(HardeningBase):
    def test_hash_chain_verifies_and_detects_tampering(self):
        zcsecurity._audit({"action": "test-one"})
        zcsecurity._audit({"action": "test-two"})
        self.assertTrue(zcsecurity.verify_audit_chain()["ok"])
        self.assertEqual(zcsecurity.verify_audit_chain()["hashed"], 2)

        lines = zcsecurity.AUDIT_LOG.read_text(encoding="utf-8").splitlines()
        record = json.loads(lines[1])
        record["action"] = "tampered"
        lines[1] = json.dumps(record, ensure_ascii=False, sort_keys=True)
        zcsecurity.AUDIT_LOG.write_text("\n".join(lines) + "\n", encoding="utf-8")
        result = zcsecurity.verify_audit_chain()
        self.assertFalse(result["ok"])
        self.assertEqual(result["broken_at"], 1)

    def test_legacy_entries_do_not_break_chain(self):
        zcsecurity.AUDIT_LOG.parent.mkdir(parents=True, exist_ok=True)
        zcsecurity.AUDIT_LOG.write_text(
            json.dumps({"ts": "old", "action": "legacy"}) + "\n", encoding="utf-8")
        zcsecurity._audit({"action": "new"})
        result = zcsecurity.verify_audit_chain()
        self.assertTrue(result["ok"], result)
        self.assertEqual(result["legacy"], 1)


# ── L-04 扫描路径白名单 ──────────────────────────────────────
class TestScanPathAllowlist(HardeningBase):
    def test_perform_scan_denies_system_paths(self):
        for target in ("/", "/etc", "/proc", "/sys", "/dev", "/boot", "/usr"):
            with self.subTest(target=target):
                result = zcsecurity.perform_scan(target, lang="en", mode="quick", online=False)
                self.assertFalse(result["ok"], result)
                self.assertEqual(result["code"], "scan-path-denied")

    def test_perform_scan_allows_temp_target(self):
        target = avfixtures.write_file(self.scan_root / "clean.sh", avfixtures.CLEAN_TEXT)
        result = zcsecurity.perform_scan(str(target), lang="en", mode="quick", online=False)
        self.assertTrue(result["ok"], result)
        self.assertTrue(result["clean"])

    def test_posix_scan_whitelist(self):
        self.assertTrue(zcav._posix_scan_allowed("/media/usb/file"))
        self.assertTrue(zcav._posix_scan_allowed("/mnt/usb/file"))
        self.assertTrue(zcav._posix_scan_allowed("/home/u/file"))
        self.assertTrue(zcav._posix_scan_allowed("/root/Downloads/file"))
        self.assertTrue(zcav._posix_scan_allowed("/root/.local/share/zcarplay/apps/x"))
        self.assertFalse(zcav._posix_scan_allowed("/"))
        self.assertFalse(zcav._posix_scan_allowed("/root/.ssh/id_rsa"))
        self.assertFalse(zcav._posix_scan_allowed("/etc/passwd"))


# ── I-01 Ed25519 纯 Python 回退 ──────────────────────────────
class TestEd25519Fallback(HardeningBase):
    def test_valid_signature_verifies(self):
        message = b"zaiyi-ed25519-test"
        public, signature = avfixtures.ed25519_sign(message)
        self.assertTrue(zcsecurity._ed_verify_py(public, signature, message))

    def test_non_canonical_s_is_rejected(self):
        message = b"zaiyi-ed25519-test"
        public, signature = avfixtures.ed25519_sign(message)
        bad = signature[:32] + zcsecurity._L.to_bytes(32, "little")
        self.assertFalse(zcsecurity._ed_verify_py(public, bad, message))

    def test_small_order_points_are_rejected(self):
        message = b"zaiyi-ed25519-test"
        public, signature = avfixtures.ed25519_sign(message)
        identity = avfixtures._ed_encode((0, 1))
        self.assertFalse(zcsecurity._ed_verify_py(identity, signature, message))
        self.assertFalse(zcsecurity._ed_verify_py(public, identity + signature[32:], message))

    def test_invalid_point_encoding_is_rejected(self):
        message = b"zaiyi-ed25519-test"
        _, signature = avfixtures.ed25519_sign(message)
        self.assertFalse(zcsecurity._ed_verify_py(b"\xff" * 32, signature, message))


if __name__ == "__main__":
    unittest.main()
