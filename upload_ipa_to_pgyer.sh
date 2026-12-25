#!/bin/sh
# sh upload_ipa_to_pgyer.sh [--dry-run] ["/path/to/简记账.ipa"]
# 无参数时从项目根目录、build/、桌面 SimpleBookkeeping* 目录选取最新的同版本同构建号安装包。
# 读取本地 upload_pgyer.md 或 PGYER_API_KEY，可选 PGYER_UPDATE_DESCRIPTION。
# 蒲公英默认公开安装。如需密码安装，请先设置 PGYER_INSTALL_PASSWORD。
# https://www.pgyer.com/doc/view/api_upload
set -eu
exec python3 - "$0" "$@" <<'PY'
import argparse
import json
import os
import plistlib
import re
import subprocess
import sys
import time
import zipfile
from pathlib import Path
from urllib.parse import urlencode, urlsplit

root = Path(sys.argv[1]).resolve().parent
api = "https://www.pgyer.com/apiv2/app/"
bundle_id = "com.yolanda.jianjizhang"
parser = argparse.ArgumentParser(prog="sh upload_ipa_to_pgyer.sh", description="上传简记账 IPA 并等待蒲公英发布完成")
parser.add_argument("ipa", nargs="?", type=Path, help="指定 IPA 路径，省略时查找项目当前版本")
parser.add_argument("--dry-run", action="store_true", help="只检查本地配置和安装包，不访问网络")
args = parser.parse_args(sys.argv[2:])


def read_key():
    key = os.getenv("PGYER_API_KEY", "").strip()
    config = root / "upload_pgyer.md"
    if not key and config.is_file():
        # 只提取 API Key。快速上传接口无需 App Key，也不执行 Markdown 中的内容。
        match = re.search(r"(?im)^[ \t]*API[ \t]+key[ \t]*[:：][ \t]*(\S+)",
                          config.read_text(encoding="utf-8-sig"))
        if match:
            key = match[1]
    if not key:
        sys.exit("缺少 API Key。请配置同目录的 upload_pgyer.md 或 PGYER_API_KEY。")
    return key


def inspect_ipa(path):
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
        if info.get("CFBundleIdentifier") != bundle_id:
            raise ValueError("Bundle ID 与简记账不符")
        return str(info["CFBundleShortVersionString"]), str(info["CFBundleVersion"])


def choose_ipa():
    if args.ipa:
        path = args.ipa.expanduser().resolve()
        return path, inspect_ipa(path)

    config = (root / "Config/Shared.xcconfig").read_text()
    settings = dict(re.findall(r"(?m)^(\w+)[ \t]*=[ \t]*(\S+)", config))
    target = settings["MARKETING_VERSION"], settings["CURRENT_PROJECT_VERSION"]
    files = list(root.glob("*.ipa")) + list((root / "build").rglob("*.ipa"))
    files += list((Path.home() / "Desktop").glob("SimpleBookkeeping*/*.ipa"))
    for path in sorted(files, key=lambda p: p.stat().st_mtime, reverse=True):
        try:
            if inspect_ipa(path) == target:
                return path, target
        except (OSError, ValueError, KeyError, zipfile.BadZipFile, plistlib.InvalidFileException):
            continue
    sys.exit(f"未找到简记账 {target[0]} ({target[1]}) 的可用 IPA。请导出到项目根目录或 build/，"
             '也可指定路径：sh upload_ipa_to_pgyer.sh "/路径/简记账.ipa"')


def curl(stage, url, options, timeout):
    # 通过标准输入传递配置，避免密钥、安装密码和临时签名出现在进程参数中。
    lines = [("url", url)] + options
    config = "".join(f"{name} = {json.dumps(value, ensure_ascii=False)}\n" for name, value in lines)
    result = subprocess.run(
        ["curl", "-q", "--silent", "--proto", "=https", "--connect-timeout", "15",
         "--max-time", str(timeout), "--write-out", "\n%{http_code}", "--config", "-"],
        input=config.encode(), stdout=subprocess.PIPE)
    if result.returncode:
        sys.exit(f"{stage}请求失败（curl {result.returncode}），请检查网络及超时情况。")
    body, _, code = result.stdout.rpartition(b"\n")
    if not code.startswith(b"2"):
        sys.exit(f"{stage}失败（HTTP {code.decode()}）。")
    return body


def request(stage, method, fields, timeout=30):
    fields["_api_key"] = key
    if method == "buildInfo":
        body = curl(stage, api + method + "?" + urlencode(fields), [], timeout)
    else:
        body = curl(stage, api + method, [("data", urlencode(fields))], timeout)
    try:
        response = json.loads(body)
        code = int(response["code"])
    except (ValueError, TypeError, KeyError):
        sys.exit(f"{stage}返回了无效的 JSON 或状态码。")
    if code == 0 and isinstance(response.get("data"), dict):
        return response["data"]
    if method == "buildInfo" and code in (1246, 1247):
        return None
    message = str(response.get("message") or "请检查蒲公英后台").replace(key, "***")
    sys.exit(f"{stage}失败（{code}）{message}")


def upload(path):
    fields = {"buildType": "ios"}
    if os.getenv("PGYER_UPDATE_DESCRIPTION"):
        fields["buildUpdateDescription"] = os.environ["PGYER_UPDATE_DESCRIPTION"]
    if os.getenv("PGYER_INSTALL_PASSWORD"):
        fields.update(buildInstallType="2", buildPassword=os.environ["PGYER_INSTALL_PASSWORD"])
    print("正在获取上传凭证…", flush=True)
    token = request("获取上传凭证", "getCOSToken", fields)
    endpoint, params = token["endpoint"], token["params"]
    if not endpoint.startswith("https://") or not urlsplit(endpoint).hostname or not token["key"]:
        sys.exit("蒲公英返回的上传地址或文件标识无效。")
    form = [("form-string", f"{name}={params[name]}") for name in
            ("key", "signature", "x-cos-security-token")]
    escaped = str(path).replace("\\", "\\\\").replace('"', '\\"')
    form.append(("form", f'file=@"{escaped}";type=application/octet-stream'))
    print("正在上传 IPA…", flush=True)
    curl("上传 IPA", endpoint, form, 1800)

    print("文件传输完成，正在等待蒲公英发布…", flush=True)
    deadline = time.monotonic() + 300
    while time.monotonic() < deadline:
        remaining = max(1, int(deadline - time.monotonic()))
        data = request("查询发布状态", "buildInfo", {"buildKey": token["key"]}, min(30, remaining))
        if data is not None:
            if not (data.get("buildKey") or data.get("buildShortcutUrl") or data.get("buildStatus") == "published"):
                sys.exit("未取得明确的发布结果，请在蒲公英后台核对。")
            print("蒲公英发布成功")
            if data.get("buildShortcutUrl"):
                print("安装地址：https://www.pgyer.com/" + data["buildShortcutUrl"])
            if data.get("buildQRCodeURL"):
                print("二维码：" + data["buildQRCodeURL"])
            return
        time.sleep(min(4, max(0, deadline - time.monotonic())))
    sys.exit("发布状态查询已超时，请到蒲公英版本列表核对结果，避免重复上传。")


try:
    path, (version, build) = choose_ipa()
    key = read_key()
    print(f"简记账 {version} ({build})  {path}")
    print("安装方式：密码安装" if os.getenv("PGYER_INSTALL_PASSWORD") else "安装方式：平台默认（公开安装）")
    if args.dry_run:
        print("本地检查通过，未发起网络请求。")
    else:
        upload(path)
except (OSError, ValueError, zipfile.BadZipFile, plistlib.InvalidFileException) as error:
    sys.exit(f"操作失败：{error}")
except (KeyError, TypeError) as error:
    sys.exit(f"缺少或无法解析配置、IPA 或接口字段：{error}")
PY
