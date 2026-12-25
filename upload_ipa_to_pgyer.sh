#!/bin/sh
# 简记账企业分发。用 sh upload_ipa_to_pgyer.sh --help 查看用法。
# https://www.pgyer.com/doc/view/api_upload
set +x
set -eu
umask 077
exec python3 - "$0" "$@" <<'PY'
import argparse
import datetime
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path
from urllib.parse import urlencode, urlsplit

root = Path(sys.argv[1]).resolve().parent
app = "SimpleBookkeeping"
api = "https://www.pgyer.com/apiv2/app/"
bundle_id = "com.yolanda.jianjizhang"
team = os.getenv("ENTERPRISE_TEAM_ID", "4NX335G8BX")
parser = argparse.ArgumentParser(prog="sh upload_ipa_to_pgyer.sh", allow_abbrev=False,
    description="简记账企业分发。默认归档当前工作区、导出并上传蒲公英，默认邀请安装。",
    epilog="配置文件为脚本旁的 upload_pgyer.md。环境变量 PGYER_API_KEY、PGYER_APP_KEY、"
           "PGYER_UPDATE_DESCRIPTION 可覆盖配置和 README 更新记录。")
mode = parser.add_mutually_exclusive_group()
mode.add_argument("--check", action="store_true", help="检查 Release 配置、README 和 Git 状态，不打包、不上传")
mode.add_argument("--archive", action="store_true", help="只归档、导出及校验企业 IPA，无需蒲公英密钥")
mode.add_argument("--publish", action="store_true", help="重新打包并发布，配合 --dry-run 可演练打包")
mode.add_argument("--existing", action="store_true", help="自动选取当前版本和构建号的已有 IPA")
parser.add_argument("ipa", nargs="?", type=Path, help="直接使用指定 IPA（允许历史版本），跳过归档")
parser.add_argument("--dry-run", action="store_true", help="检查已有 IPA 和配置，不访问蒲公英。加 --publish 时先归档")
parser.add_argument("--install", choices=("invite", "password", "public"), help="安装方式，设置 PGYER_INSTALL_PASSWORD 时默认密码安装")
args = parser.parse_args(sys.argv[2:])
if args.ipa and (args.check or args.archive or args.existing or args.publish):
    parser.error("指定 IPA 只需传入路径，可配合 --dry-run 或 --install")
if (args.check or args.archive) and (args.dry_run or args.install):
    parser.error("--check 和 --archive 请单独使用")

# 不把蒲公英凭据传给 Xcode、构建阶段脚本或其他子进程。
key = os.environ.pop("PGYER_API_KEY", "").strip()
app_key = os.environ.pop("PGYER_APP_KEY", "").strip()
password = os.environ.pop("PGYER_INSTALL_PASSWORD", "")
description = os.environ.pop("PGYER_UPDATE_DESCRIPTION", "")
install = args.install or ("password" if password else "invite")
stage = "初始化"


def step(name):
    global stage
    stage = name
    print(f"\n[{name}]", flush=True)


def fail(message):
    sys.exit(f"[中断] {stage}。{message}")


def read_config():
    global key, app_key
    config = root / "upload_pgyer.md"
    if config.is_file():
        # 只识别字段，绝不执行 Markdown。
        text = config.read_text(encoding="utf-8-sig")
        def field(name):
            match = re.search(r"(?im)^[ \t]*" + name + r"[ \t]*key[ \t]*[:：][ \t]*(\S+)", text)
            return match[1] if match else ""
        key = key or field("API")
        app_key = app_key or field("App")
    if not key:
        fail("缺少 API Key，请配置 upload_pgyer.md 或 PGYER_API_KEY。")
    if install == "password" and not password.strip():
        fail("密码安装需要设置 PGYER_INSTALL_PASSWORD。")
    print("安装方式", {"invite": "邀请安装", "password": "密码安装", "public": "公开安装"}[install])
    print("App Key 已配置，上传前将核对应用。" if app_key else "未配置 App Key，将跳过远端应用预检。")


def release_notes():
    readme = root / "README.md"
    if not readme.is_file():
        return {}
    notes = {}
    section = re.search(r"(?ms)^## 版本更新记录[ \t]*\n(.*?)(?=^## |\Z)", readme.read_text(encoding="utf-8-sig"))
    if section:
        for part in re.split(r"(?m)^### +", section[1])[1:]:
            title, _, body = part.partition("\n")
            version = title.split(" ", 1)[0]
            notes[version] = body.strip().replace("**", "")
    return notes


def target_version():
    config = (root / "Config/Shared.xcconfig").read_text()
    settings = dict(re.findall(r"(?m)^(\w+)[ \t]*=[ \t]*(\S+)", config))
    return settings["MARKETING_VERSION"], settings["CURRENT_PROJECT_VERSION"]


def build_command():
    command = ["xcodebuild", "-workspace", app + ".xcworkspace", "-scheme", app,
               "-configuration", "Release", "-destination", "generic/platform=iOS",
               "-disableAutomaticPackageResolution"]
    if os.getenv("ENTERPRISE_TEAM_ID"):
        command.append("DEVELOPMENT_TEAM=" + team)
    return command


def preflight():
    step("读取真机 Release 配置")
    result = subprocess.run(build_command() + ["-showBuildSettings", "-json"], cwd=root, stdout=subprocess.PIPE)
    if result.returncode:
        fail("请检查 Xcode、工作区、Pods 以及已锁定的 Swift Package 依赖。")
    targets = [item["buildSettings"] for item in json.loads(result.stdout) if item["target"] == app]
    if len(targets) != 1:
        fail("找不到唯一的简记账主应用 Target。")
    settings = targets[0]
    version = settings["MARKETING_VERSION"], settings["CURRENT_PROJECT_VERSION"]
    if settings["PRODUCT_BUNDLE_IDENTIFIER"] != bundle_id or settings["PLATFORM_NAME"] != "iphoneos":
        fail("真机 Bundle ID 或目标平台与简记账不符。")
    if settings["DEVELOPMENT_TEAM"] != team or not re.fullmatch(r"[A-Z0-9]{10}", team):
        fail("签名团队不符，请核对 DEVELOPMENT_TEAM 或 ENTERPRISE_TEAM_ID。")
    if version != target_version() or not all(version):
        fail("Release 版本号、构建号与 Config/Shared.xcconfig 不一致。")
    print(f"简记账 {version[0]} ({version[1]})  {bundle_id}  Team {team}")
    return version


def check_release(version, notes):
    step("检查版本记录和 Git 状态")
    if next(iter(notes), None) != version or not notes.get(version):
        fail(f"README.md 最新版本记录应为 {version}，且需包含更新说明。")
    result = subprocess.run(["git", "status", "--porcelain", "--untracked-files=all"],
                            cwd=root, stdout=subprocess.PIPE)
    if result.returncode:
        fail("无法读取 Git 状态。")
    if subprocess.run(["git", "ls-files", "--error-unmatch", "upload_pgyer.md"],
                      cwd=root, capture_output=True).returncode == 0:
        fail("upload_pgyer.md 已纳入 Git，请移出版本控制。")
    if result.stdout:
        print(f"[提醒] 工作区有 {len(result.stdout.splitlines())} 项未提交改动，归档会使用当前工作区。")
    print("Release 配置及版本记录检查通过。")


def xcode(command, log):
    print(f"日志 {log}", flush=True)
    with log.open("wb") as output:
        result = subprocess.run(command, cwd=root, stdout=output, stderr=subprocess.STDOUT)
    if result.returncode:
        text = log.read_text(errors="replace")
        for pattern, hint in [("No Accounts", "请检查 Xcode 中的开发者账号。"),
                              ("No profiles for", "请检查简记账的企业描述文件。"),
                              ("No signing certificate", "请检查签名证书和对应私钥。")]:
            if pattern in text:
                print(hint, file=sys.stderr)
        fail(f"Xcode 退出码 {result.returncode}，详见 {log}")


def archive_ipa(version):
    step("归档当前工作区")
    base = root / "build" / "releases"
    base.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime("%Y%m%d-%H%M%S")
    out = Path(tempfile.mkdtemp(prefix=f"{stamp}-{version[0]}-{version[1]}-", dir=base))
    archive = out / (app + ".xcarchive")
    export = out / "Export"
    options = out / "ExportOptions.plist"
    settings = dict(method="enterprise", destination="export", teamID=team, signingStyle="automatic",
                    stripSwiftSymbols=True, thinning="<none>")
    profile = os.getenv("ENTERPRISE_PROFILE_UUID")
    if profile:
        if not re.fullmatch(r"[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}", profile):
            fail("ENTERPRISE_PROFILE_UUID 格式无效。")
        settings.update(signingStyle="manual", provisioningProfiles={bundle_id: profile})
    options.write_bytes(plistlib.dumps(settings))
    # 并行归档时隔离 Xcode 中间文件，复用预检时已解析的依赖。
    with tempfile.TemporaryDirectory(prefix="SimpleBookkeeping-build-") as derived:
        xcode(build_command() + ["-derivedDataPath", derived, "-archivePath", str(archive), "archive"],
              out / "archive.log")
    step("导出企业 IPA")
    xcode(["xcodebuild", "-exportArchive", "-archivePath", str(archive), "-exportPath", str(export),
           "-exportOptionsPlist", str(options)], out / "export.log")
    files = list(export.glob("*.ipa"))
    if len(files) != 1:
        fail(f"导出目录未找到唯一 IPA，请检查 {export}。")
    return files[0]


def inspect_ipa(path, verify=True):
    if not path.is_file() or path.suffix.lower() != ".ipa":
        raise ValueError("请指定可读的 .ipa 文件")
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        if any(name.split("/")[-1].lower() == "upload_pgyer.md" for name in names):
            raise ValueError("包内含 upload_pgyer.md，请移除密钥文件并重新导出")
        manifests = [name for name in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
        if len(manifests) != 1:
            raise ValueError("找不到唯一的主应用 Info.plist")
        info = plistlib.loads(archive.read(manifests[0]))
        if not isinstance(info, dict) or info.get("CFBundleIdentifier") != bundle_id:
            raise ValueError("Bundle ID 与简记账不符")
        version = str(info["CFBundleShortVersionString"]), str(info["CFBundleVersion"])
        if not all(re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", value) for value in version):
            raise ValueError("IPA 版本号或构建号无效")
        if verify:
            main = manifests[0].rsplit("/", 1)[0]
            profile = main + "/embedded.mobileprovision"
            if names.count(profile) != 1:
                raise ValueError("缺少唯一的企业描述文件")
            verify_enterprise(archive, main, archive.read(profile))
        return version


def verify_enterprise(archive, main, data):
    result = subprocess.run(["security", "cms", "-D"], input=data, capture_output=True)
    if result.returncode:
        fail("无法解析企业描述文件。")
    profile = plistlib.loads(result.stdout)
    if (profile.get("ProvisionsAllDevices") is not True or team not in profile["TeamIdentifier"]
            or profile["Entitlements"].get("get-task-allow") is not False):
        fail("不是指定团队的企业分发包。")
    if profile["ExpirationDate"] <= datetime.datetime.utcnow():
        fail("企业描述文件已过期。")
    with tempfile.TemporaryDirectory(prefix="SimpleBookkeeping-") as folder:
        archive.extractall(folder)
        target = str(Path(folder) / main)
        if subprocess.run(["codesign", "--verify", "--deep", "--strict", target]).returncode:
            fail("应用签名校验失败，请重新导出。")
        signed = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", target], capture_output=True)
        if signed.returncode:
            fail("无法读取应用签名权限。")
        entitlements = plistlib.loads(signed.stdout)
        if (entitlements.get("application-identifier") != team + "." + bundle_id
                or entitlements.get("get-task-allow") is not False):
            fail("应用签名与简记账的企业分发要求不符。")
    print("企业签名校验通过，描述文件有效期至", profile["ExpirationDate"].date(), "UTC")


def choose_ipa(target):
    files = list(root.glob("*.ipa")) + list((root / "build").rglob("*.ipa"))
    files += list((Path.home() / "Desktop").glob("SimpleBookkeeping*/*.ipa"))
    for path in sorted((p for p in files if p.is_file()), key=lambda p: p.stat().st_mtime_ns, reverse=True):
        try:
            if inspect_ipa(path, verify=False) == target:
                return path
        except (OSError, ValueError, KeyError, zipfile.BadZipFile, plistlib.InvalidFileException):
            continue
    fail(f"未找到简记账 {target[0]} ({target[1]}) 的可用 IPA，请先运行 --archive 或指定路径。")


def curl(url, options, timeout, expected=200):
    # 配置经标准输入交给 curl，密钥、安装密码、临时签名不出现在命令行或日志。
    lines = [("url", url)] + options
    config = "".join(f"{name} = {json.dumps(value, ensure_ascii=False)}\n" for name, value in lines)
    result = subprocess.run(
        ["curl", "-q", "--silent", "--proto", "=https", "--connect-timeout", "15",
         "--max-time", str(timeout), "--write-out", "\n%{http_code}", "--config", "-"],
        input=config.encode(), capture_output=True)
    if result.returncode:
        fail(f"curl 退出码 {result.returncode}，请检查网络及超时情况。")
    body, _, code = result.stdout.rpartition(b"\n")
    if code != str(expected).encode():
        status = code.decode() if code.isdigit() else "未知"
        fail(f"收到 HTTP {status}，预期 HTTP {expected}。")
    return body


def request(method, fields, timeout=30):
    fields["_api_key"] = key
    if method == "buildInfo":
        body = curl(api + method + "?" + urlencode(fields), [], timeout)
    else:
        body = curl(api + method, [("data", urlencode(fields))], timeout)
    try:
        response = json.loads(body)
        code = str(response["code"])
    except (ValueError, TypeError, KeyError):
        fail("返回了无效的 JSON 或状态码。")
    if code == "0" and isinstance(response.get("data"), dict):
        return response["data"]
    if method == "buildInfo" and code in ("1246", "1247"):
        return None
    if not code.isdigit() or code == "0":
        fail("蒲公英返回的状态码或数据格式异常。")
    message = str(response.get("message") or "请检查蒲公英后台")
    for secret in (key, app_key, password):
        if secret:
            message = message.replace(secret, "***")
    fail(f"蒲公英错误码 {code}，{message}")


def upload(path, version, notes):
    if app_key:
        step("核对蒲公英应用")
        info = request("view", {"appKey": app_key})
        if str(info.get("buildType")) != "1" or info.get("buildIdentifier") != bundle_id:
            fail("App Key 指向的应用与简记账 iOS 版不符，已取消上传。")
    step("获取上传凭证")
    fields = {"buildType": "ios", "buildInstallType": {"public": "1", "password": "2", "invite": "3"}[install]}
    if notes:
        fields["buildUpdateDescription"] = notes
    if install == "password":
        fields["buildPassword"] = password
    token = request("getCOSToken", fields)
    endpoint, params, object_key = token["endpoint"], token["params"], token["key"]
    if not isinstance(endpoint, str) or not endpoint.startswith("https://") or not urlsplit(endpoint).hostname:
        fail("上传地址无效。")
    names = ("key", "signature", "x-cos-security-token")
    if not all(isinstance(params[name], str) and params[name].strip() for name in names) or params["key"] != object_key:
        fail("上传凭证不完整或文件标识不一致。")
    form = [("form-string", f"{name}={params[name]}") for name in names]
    escaped = str(path).replace("\\", "\\\\").replace('"', '\\"')
    form.append(("form", f'file=@"{escaped}";type=application/octet-stream'))
    step("上传 IPA")
    curl(endpoint, form, 1800, expected=204)

    step("等待蒲公英确认发布")
    deadline = time.monotonic() + 300
    while time.monotonic() < deadline:
        remaining = max(1, int(deadline - time.monotonic()))
        data = request("buildInfo", {"buildKey": object_key}, min(30, remaining))
        if data is not None:
            if data == {"buildStatus": "published"}:
                print("蒲公英已确认发布，未返回版本详情，请在后台核对。")
                return
            actual = str(data.get("buildVersion")), str(data.get("buildVersionNo"))
            if (not data.get("buildKey") or data.get("buildIdentifier") != bundle_id or actual != version
                    or str(data.get("buildType", 1)) != "1"):
                fail("发布结果缺少版本信息或与 IPA 的应用、版本号、构建号不符。")
            print(f"蒲公英已确认发布简记账 {version[0]} ({version[1]})")
            shortcut = data.get("buildShortcutUrl")
            if isinstance(shortcut, str) and re.fullmatch(r"[A-Za-z0-9_-]+", shortcut):
                print("安装地址 https://www.pgyer.com/" + shortcut)
            qr = data.get("buildQRCodeURL")
            if isinstance(qr, str) and re.fullmatch(r"https://[^\s]+", qr):
                print("二维码", qr)
            return
        time.sleep(min(4, max(0, deadline - time.monotonic())))
    fail("发布状态查询已超时。")


def main():
    notes = release_notes()
    if args.check:
        check_release(preflight()[0], notes)
        return
    if not args.archive:
        step("检查蒲公英配置")
        read_config()
    if args.ipa:
        path = args.ipa.expanduser().resolve()
        target = None
    elif args.existing or (args.dry_run and not args.publish):
        step("查找当前版本的 IPA")
        target = target_version()
        path = choose_ipa(target)
    else:
        target = preflight()
        path = archive_ipa(target)

    step("校验 IPA")
    print("文件", path)
    version = inspect_ipa(path)
    if target and version != target:
        fail(f"导出版本应为 {target[0]} ({target[1]})，实际为 {version[0]} ({version[1]})。")
    print(f"简记账 {version[0]} ({version[1]})  {bundle_id}")
    if args.archive:
        print("归档导出完成，未上传。")
        return
    text = description or notes.get(version[0], "")
    print("更新说明来源", "PGYER_UPDATE_DESCRIPTION" if description else ("README.md" if text else "无"))
    if args.dry_run:
        print("本地检查通过，未请求蒲公英。")
        return
    upload(path, version, text)


try:
    main()
except KeyboardInterrupt:
    sys.exit(130)
except (OSError, ValueError, zipfile.BadZipFile, plistlib.InvalidFileException) as error:
    fail(f"操作失败，{error}")
except (KeyError, TypeError) as error:
    fail(f"缺少或无法解析配置、IPA 或接口字段，{error}")
finally:
    if sys.exc_info()[0] and stage in ("上传 IPA", "等待蒲公英确认发布"):
        print("请先在蒲公英版本列表核对结果，避免重复上传。", file=sys.stderr)
PY
