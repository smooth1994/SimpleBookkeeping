"""Offline CLI checks. Run with python3 Tests/test_pgyer.py, no Apple or PGYER account required."""
import datetime
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

APP = "com.yolanda.jianjizhang"
TEAM = "4NX335G8BX"
SCRIPT = "upload_ipa_to_pgyer.sh"


def fake_tool(tool):
    """Test doubles are installed only in the temporary project's PATH."""
    root = Path(__file__).parent
    scenario = os.environ["SCENARIO"]
    args = sys.argv[1:]
    assert not any(k.startswith("PGYER_") for k in os.environ)
    if tool == "security":
        expiry = datetime.datetime(2020 if scenario == "expired" else 2099, 1, 1)
        profile = dict(ProvisionsAllDevices=True, TeamIdentifier=[TEAM], ExpirationDate=expiry,
                       Entitlements={"get-task-allow": False})
        sys.stdout.buffer.write(plistlib.dumps(profile))
    elif tool == "codesign":
        if "--verify" in args:
            sys.exit(int(scenario == "bad-signature"))
        sys.stdout.buffer.write(plistlib.dumps({"application-identifier": TEAM + "." + APP, "get-task-allow": False}))
    elif tool == "xcodebuild":
        if "-showBuildSettings" in args:
            settings = dict(MARKETING_VERSION="3.0.0", CURRENT_PROJECT_VERSION="6",
                            DEVELOPMENT_TEAM=TEAM, PLATFORM_NAME="iphoneos", PRODUCT_BUNDLE_IDENTIFIER=APP)
            print(json.dumps([dict(target="Other"), dict(target="SimpleBookkeeping", buildSettings=settings)]))
        elif "-exportArchive" in args:
            out = Path(args[args.index("-exportPath") + 1])
            out.mkdir()
            shutil.copy(root / "sample.ipa", out / "简记账.ipa")
        else:
            assert "-derivedDataPath" in args and "archive" in args
    elif tool == "curl":
        assert "--config" in args and "=https" in args
        assert not any(secret in str(args) for secret in ("test&key", "test-app", "test-pass"))
        config = [line.split(" = ", 1) for line in sys.stdin.read().splitlines()]
        options = [(k, json.loads(v)) for k, v in config]
        url = urlsplit(dict(options)["url"])
        method = url.path.split("/")[-1]
        with (root / "calls").open("a") as file:
            file.write(method + "\n")
        if method != "upload":
            fields = parse_qs(url.query if method == "buildInfo" else dict(options)["data"])
            assert fields["_api_key"] == ["test&key"]
        code, status, data = 0, 200, {}
        if method == "view":
            assert fields["appKey"] == ["test-app"]
            data = dict(buildIdentifier="wrong" if scenario == "wrong-app" else APP, buildType=1)
        elif method == "getCOSToken":
            assert fields["buildType"] == ["ios"]
            assert fields["buildInstallType"] == [{"password": "2", "public": "1"}.get(scenario, "3")]
            assert fields.get("buildPassword") == (["test-pass"] if scenario == "password" else None)
            assert fields["buildUpdateDescription"] == ["手写 & 说明" if scenario == "password" else "- 月度预算"]
            params = {"key": "apps/demo+1", "signature": "signature-value", "x-cos-security-token": "session-value"}
            data = dict(key=params["key"], params=params, endpoint="https://example.invalid/upload")
            if scenario == "api-error":
                code = 1001
        elif method == "upload":
            assert ("form-string", "key=apps/demo+1") in options
            assert dict(options)["form"].startswith('file=@"')
            status = 200 if scenario == "unexpected-http" else 204
        elif method == "buildInfo":
            assert fields["buildKey"] == ["apps/demo+1"]
            count = (root / "calls").read_text().count(method)
            data = dict(buildKey="build", buildVersion="3.0.0", buildIdentifier=APP,
                        buildVersionNo="7" if scenario == "wrong-build" else "6",
                        buildBuildVersion=333, buildShortcutUrl="demo")
            if scenario == "pending" and count < 3:
                code = 1245 + count
            if scenario == "query-expired":
                code = 1248
            if scenario == "published":
                data = {"buildStatus": "published"}
        else:
            raise AssertionError(method)
        print(json.dumps(dict(code=code, data=data, message="test&key test-app")))
        print(status, end="")


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.script = self.root / SCRIPT
        shutil.copy(Path(__file__).resolve().parents[1] / SCRIPT, self.script)
        # No fallback to a real curl or Xcode, even if a mock is missing.
        (self.root / "python3").symlink_to(sys.executable)
        for name in ("security", "codesign", "xcodebuild", "curl"):
            cmd = self.root / name
            cmd.write_text("#!/usr/bin/env python3\n" + Path(__file__).read_text())
            cmd.chmod(0o700)
        (self.root / "Config").mkdir()
        (self.root / "Config/Shared.xcconfig").write_text("MARKETING_VERSION = 3.0.0\nCURRENT_PROJECT_VERSION = 6\n")
        (self.root / "README.md").write_text("## 版本更新记录\n### 3.0.0 · 预算\n- **月度预算**\n### 2.2.0 · 旧版\n- 旧版\n")
        (self.root / "upload_pgyer.md").write_text("API Key：test&key\nApp key: test-app\n")
        self.ipa = self.root / "简记账 3.0,0.ipa"
        with zipfile.ZipFile(self.ipa, "w") as z:
            info = dict(CFBundleVersion="6", CFBundleShortVersionString="3.0.0", CFBundleIdentifier=APP)
            z.writestr("Payload/Test.app/Info.plist", plistlib.dumps(info))
            z.writestr("Payload/Test.app/embedded.mobileprovision", b"profile")
        self.calls = self.root / "calls"

    def invoke(self, scenario, *args, **extra):
        self.calls.write_text("")
        env = dict(PATH=str(self.root), HOME=str(self.root), SCENARIO=scenario, **extra)
        p = subprocess.run(["/bin/sh", str(self.script), *args], env=env, capture_output=True, timeout=30, text=True)
        output = p.stdout + p.stderr
        for secret in ("test&key", "test-app", "test-pass", "signature-value", "session-value"):
            self.assertNotIn(secret, output)
        return p.returncode, output, self.calls.read_text().splitlines()

    def test_archive_and_dry_run_never_upload(self):
        shutil.copy(self.ipa, self.root / "sample.ipa")
        for args in [("--dry-run",), ("--dry-run", self.ipa), ("--publish", "--dry-run"), ("--archive",)]:
            rc, output, calls = self.invoke("ok", *args)
            self.assertEqual((rc, calls), (0, []), output)

    def test_no_argument_archives_and_publishes_by_invitation(self):
        shutil.copy(self.ipa, self.root / "sample.ipa")
        rc, output, calls = self.invoke("ok")
        self.assertEqual(rc, 0, output)
        self.assertIn("归档当前工作区", output)
        self.assertEqual(calls, ["view", "getCOSToken", "upload", "buildInfo"])

    def test_modes_notes_and_confirmation(self):
        for mode in ("password", "public", "published", "pending"):
            params = dict(PGYER_INSTALL_PASSWORD="test-pass", PGYER_UPDATE_DESCRIPTION="手写 & 说明") if mode == "password" else {}
            args = ["--install", "public"] if mode == "public" else []
            rc, output, calls = self.invoke(mode, self.ipa, *args, **params)
            self.assertEqual(rc, 0, output)
            self.assertIn("已确认发布", output)
            self.assertEqual(calls.count("buildInfo"), 3 if mode == "pending" else 1)
            self.assertEqual(calls.count("upload"), 1)

    def test_stop_at_first_failure(self):
        for scenario, count, message in [("bad-signature", 0, "签名校验失败"), ("expired", 0, "已过期"),
                                         ("wrong-app", 1, "不符"), ("api-error", 2, "1001"),
                                         ("unexpected-http", 3, "预期 HTTP 204"), ("wrong-build", 4, "不符"),
                                         ("query-expired", 4, "1248")]:
            rc, output, calls = self.invoke(scenario, "--existing")
            self.assertNotEqual(rc, 0, scenario)
            self.assertIn(message, output)
            self.assertEqual(len(calls), count, output)

    def test_reject_embedded_config(self):
        with zipfile.ZipFile(self.ipa, "a") as archive:
            archive.writestr("Payload/Test.app/upload_pgyer.md", "dummy")
        rc, output, calls = self.invoke("ok", self.ipa)
        self.assertNotEqual(rc, 0)
        self.assertIn("包内含", output)
        self.assertEqual(calls, [])


if __name__ == "__main__":
    if Path(__file__).name in {"security", "codesign", "xcodebuild", "curl"}:
        fake_tool(Path(__file__).name)
    else:
        unittest.main()
