"""ZaiyiAV 与 zcsecurity 的集成回归：安装闸门、扫描历史、隔离区、RPC 与 QML 动作对齐。"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

TESTS_DIR = Path(__file__).resolve().parent
SECURITY_DIR = TESTS_DIR.parent
REPO_ROOT = SECURITY_DIR.parents[1]
sys.path.insert(0, str(SECURITY_DIR))
sys.path.insert(0, str(TESTS_DIR))

import avfixtures  # noqa: E402

# 导入前把默认目录指向临时位置，避免触碰真实用户配置
_BOOT = tempfile.mkdtemp(prefix="zcsec-boot-")
os.environ.setdefault("ZC_SECURITY_CONFIG_DIR", str(Path(_BOOT) / "config"))
os.environ.setdefault("ZC_SECURITY_STATE_DIR", str(Path(_BOOT) / "state"))
os.environ["ZC_AV_OFFLINE"] = "1"

import zcav  # noqa: E402
import zcsecurity  # noqa: E402


class SecurityIntegrationBase(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="zcsec-test-")
        self.addCleanup(self._tmp.cleanup)
        self.root = Path(self._tmp.name)
        self.state = self.root / "state"
        self.config_dir = self.root / "config"
        self.scan_root = self.root / "scan"
        self.scan_root.mkdir(parents=True)
        self.baseline = avfixtures.write_baseline(self.root / "baseline.json", version="itest-%s" % id(self))

        self._env = mock.patch.dict(os.environ, {
            "ZC_SECURITY_STATE_DIR": str(self.state),
            "ZC_SECURITY_CONFIG_DIR": str(self.config_dir),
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
        self.state.mkdir(parents=True, exist_ok=True)
        self.config_dir.mkdir(parents=True, exist_ok=True)


class TestStatusAndScan(SecurityIntegrationBase):
    def test_av_status_reports_builtin_engine(self):
        status = zcsecurity.av_status()
        self.assertEqual(status["engine"], "ZaiyiAV")
        self.assertTrue(status["database"])
        self.assertGreaterEqual(status["rules"], 1)
        self.assertIsInstance(status["clamav_available"], bool)

    def test_perform_scan_records_last_scan_and_history(self):
        target = avfixtures.write_file(self.scan_root / "evil.sh", avfixtures.MALWARE_TEXT)
        result = zcsecurity.perform_scan(str(target), lang="en", mode="quick", online=False)
        self.assertFalse(result["clean"])
        self.assertEqual(result["threat_count"], 1)
        saved = json.loads(zcsecurity.LAST_SCAN.read_text(encoding="utf-8"))
        self.assertFalse(saved["clean"])
        self.assertEqual(saved["threat_count"], 1)
        history = zcav.scan_history(5)
        self.assertEqual(len(history), 1)
        self.assertFalse(history[0]["clean"])

    def test_perform_scan_history_includes_clamav_merge(self):
        target = avfixtures.write_file(self.scan_root / "evil.sh", avfixtures.MALWARE_TEXT)
        fake_status = {"engine": "ZaiyiAV", "clamav_available": True, "database": {}}
        clam = {"ok": True, "threats": [{"file": str(target), "threat": "ClamAV.Test"}]}
        with mock.patch.object(zcsecurity, "av_status", return_value=fake_status), \
                mock.patch.object(zcsecurity, "av_scan", return_value=clam):
            result = zcsecurity.perform_scan(str(target), lang="en", mode="deep", online=False)
        self.assertEqual(result["threat_count"], 2)
        history = zcav.scan_history(5)
        self.assertEqual(len(history), 1)
        self.assertEqual(history[0]["threats"], 2)

    def test_perform_scan_without_targets_reports_nothing_scanned(self):
        with mock.patch.dict(os.environ, {"ZC_AV_SCAN_ROOTS": str(self.root / "empty")}):
            result = zcsecurity.perform_scan(None, lang="en", mode="quick", online=False)
        self.assertTrue(result["clean"])
        self.assertEqual(result["scanned"], 0)
        self.assertEqual(result["message"], zcsecurity._msg("scan-no-targets", "en"))
        self.assertFalse(zcsecurity.LAST_SCAN.exists())

    def test_dispatch_scan_and_quarantine_actions(self):
        target = avfixtures.write_file(self.scan_root / "evil.sh", avfixtures.MALWARE_TEXT)
        scanned = zcsecurity.dispatch({"action": "scan", "path": str(target),
                                        "mode": "quick", "online": False, "lang": "en"})
        self.assertFalse(scanned["clean"])

        added = zcsecurity.dispatch({"action": "quarantineAdd", "path": str(target),
                                     "threat": "Test.Literal", "severity": "high", "lang": "en"})
        self.assertTrue(added["ok"], added)
        qid = added["id"]
        listed = zcsecurity.dispatch({"action": "quarantineList", "lang": "en"})
        self.assertEqual([item["id"] for item in listed["items"]], [qid])
        restored = zcsecurity.dispatch({"action": "quarantineRestore", "id": qid, "lang": "en"})
        self.assertTrue(restored["ok"], restored)
        self.assertTrue(target.exists())
        # 恢复后再次隔离，验证删除动作
        again = zcsecurity.dispatch({"action": "quarantineAdd", "path": str(target),
                                     "threat": "Test.Literal", "severity": "high", "lang": "en"})
        self.assertTrue(again["ok"], again)
        deleted = zcsecurity.dispatch({"action": "quarantineDelete", "id": again["id"], "lang": "en"})
        self.assertTrue(deleted["ok"], deleted)
        self.assertFalse(target.exists())

    def test_av_history_action_returns_entries(self):
        target = avfixtures.write_file(self.scan_root / "ok.sh", avfixtures.CLEAN_TEXT)
        zcsecurity.perform_scan(str(target), lang="en", mode="quick", online=False)
        result = zcsecurity.dispatch({"action": "avHistory", "limit": 5})
        self.assertTrue(result["ok"])
        self.assertEqual(len(result["items"]), 1)


class TestInstallGate(SecurityIntegrationBase):
    def _infected_apk(self):
        return avfixtures.make_zip(self.scan_root / "danger.apk", {
            "assets/evil.sh": avfixtures.MALWARE_TEXT,
        })

    def test_medium_install_blocks_infected_apk(self):
        pkg = self._infected_apk()
        result = zcsecurity.check_install(str(pkg), "apk", "medium", lang="en")
        self.assertFalse(result["ok"], result)
        self.assertEqual(result["code"], "av-infected")
        self.assertTrue(result["scan"]["threats"])

    def test_install_allowed_when_av_not_required(self):
        pkg = self._infected_apk()
        policy, source = zcsecurity.current_policy()
        adjusted = json.loads(json.dumps(policy))
        adjusted.setdefault("av", {})["required"] = False
        with mock.patch.object(zcsecurity, "current_policy", return_value=(adjusted, source)):
            result = zcsecurity.check_install(str(pkg), "apk", "medium", lang="en")
        self.assertTrue(result["ok"], result)

    def test_install_gate_ignores_av_disabled_switch(self):
        # av_enabled 只影响手动扫描/UI，不能关闭安装门禁。
        pkg = self._infected_apk()
        cfg = dict(zcsecurity.load_config())
        cfg["av_enabled"] = False
        zcsecurity.save_config(cfg)
        result = zcsecurity.check_install(str(pkg), "apk", "medium", lang="en")
        self.assertFalse(result["ok"], result)
        self.assertEqual(result["code"], "av-infected")

    def test_low_install_still_checks_linux_packages(self):
        cfg = dict(zcsecurity.load_config())
        cfg["level"] = "low"
        zcsecurity.save_config(cfg)
        pkg = avfixtures.make_deb(self.scan_root / "app.deb")
        result = zcsecurity.check_install(str(pkg), "deb", "low", lang="en")
        self.assertFalse(result["ok"], result)
        self.assertEqual(result["code"], "av-infected")


class TestRpcAndQml(SecurityIntegrationBase):
    def _run_rpc(self, request: dict):
        env = dict(os.environ)
        env.update({"PYTHONIOENCODING": "utf-8"})
        proc = subprocess.run(
            [sys.executable, str(SECURITY_DIR / "zcsecurity.py"), "rpc"],
            input=json.dumps(request), capture_output=True, text=True,
            encoding="utf-8", env=env, timeout=60,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return proc, json.loads(proc.stdout)

    def test_rpc_status_is_single_json_document(self):
        proc, data = self._run_rpc({"action": "status", "lang": "en"})
        self.assertTrue(data["ok"], data)
        self.assertEqual(data["av"]["engine"], "ZaiyiAV")
        first_line = proc.stdout.strip().splitlines()[0]
        self.assertTrue(first_line.startswith("{"), proc.stdout)

    def test_rpc_check_install_and_scan(self):
        pkg = avfixtures.make_zip(self.scan_root / "danger.apk", {
            "assets/evil.sh": avfixtures.MALWARE_TEXT,
        })
        _, blocked = self._run_rpc({"action": "checkInstall", "path": str(pkg),
                                    "kind": "apk", "level": "medium", "lang": "en"})
        self.assertFalse(blocked["ok"])
        self.assertEqual(blocked["code"], "av-infected")

        _, scanned = self._run_rpc({"action": "scan", "path": str(pkg),
                                    "mode": "quick", "online": False, "lang": "en"})
        self.assertFalse(scanned["clean"])

    def test_rpc_rejects_bad_json(self):
        env = dict(os.environ)
        proc = subprocess.run(
            [sys.executable, str(SECURITY_DIR / "zcsecurity.py"), "rpc"],
            input="{not json", capture_output=True, text=True, encoding="utf-8", env=env,
            timeout=60,
        )
        self.assertEqual(proc.returncode, 0)
        data = json.loads(proc.stdout)
        self.assertFalse(data["ok"])
        self.assertEqual(data["code"], "bad-request")

    def test_qml_actions_are_all_supported_by_dispatch(self):
        source = (SECURITY_DIR / "zcsecurity.py").read_text(encoding="utf-8")
        supported = set(re.findall(r'action == "([A-Za-z]+)"', source))
        self.assertIn("scan", supported)
        qml_files = [
            REPO_ROOT / "desk" / "qml" / "ZCarPlay" / "Core" / "Security.qml",
            REPO_ROOT / "desk" / "qml" / "ZCarPlay" / "Apps" / "SecurityApp.qml",
        ]
        used = set()
        for path in qml_files:
            self.assertTrue(path.exists(), path)
            used.update(re.findall(r'_call\("([A-Za-z]+)"', path.read_text(encoding="utf-8")))
        self.assertTrue(used, "未在 QML 中找到安全服务调用")
        self.assertEqual(set(), used - supported)


if __name__ == "__main__":
    unittest.main(verbosity=2)
