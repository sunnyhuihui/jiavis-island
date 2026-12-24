#!/usr/bin/env python3
"""Local, manual install. Never exports an IPA, signs in, or removes any app."""
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import ssl
import subprocess
import sys
import tempfile
import time

os.umask(0o077)
os.chdir(Path(__file__).resolve().parents[1])
os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
project = Path("Mobile/JarvisMobile.xcodeproj")
output = Path(".build/mobile-device").resolve()
bundle = "app.jiavis.island.mobile"
watch_id = bundle + ".watchkitapp"
app = output / "DerivedData/Build/Products/Release-iphoneos/JarvisMobile.app"
companion = app / "Watch/JarvisCompanion.app"


def require(value, message):
    if not value:
        raise SystemExit(message)


def run(*args, seconds=120):
    try:
        result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=seconds)
    except subprocess.TimeoutExpired:
        raise SystemExit("连接超时，请检查设备连接和解锁状态。")
    if result.returncode:
        # Xcode diagnostics can include account names and hardware identifiers.
        log = output / "last-error.log"
        log.write_bytes(result.stdout + b"\n" + result.stderr)
        err = result.stderr.decode(errors="replace").lower()
        if "locked" in err or "passcode" in err:
            raise SystemExit("设备被锁定，请解锁并重新执行。")
        raise SystemExit("操作未完成。错误记录仅保存在本机 .build/mobile-device/last-error.log")
    return result.stdout


def device(*args, timeout=20):
    split = args.index("--") if "--" in args else len(args)
    raw = run("xcrun", "devicectl", *args[:split], "--timeout", str(timeout), "--json-output", "-", *args[split:], seconds=timeout+10)
    return json.loads(raw)["result"]


def target(devices, kind):
    choices = [d for d in devices if d["hardwareProperties"].get("reality") == "physical"
               and d["hardwareProperties"].get("deviceType") == kind
               and d["connectionProperties"].get("pairingState") == "paired"]
    ready = [d for d in choices if d["connectionProperties"].get("tunnelState") == "connected"]
    if len(ready) == 1:
        return ready[0]
    if kind == "appleWatch" and len(choices) == 1:
        return choices[0]
    return None


def team():
    hashes = re.findall(rb'([0-9A-Fa-f]{40}) "Apple Development:', run("security", "find-identity", "-v", "-p", "codesigning"))
    require(len(hashes) == 1, "请先在 Xcode 确认可用的个人开发团队。")
    certs = run("security", "find-certificate", "-a", "-c", "Apple Development", "-p")
    for cert in re.findall(rb"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", certs, re.S):
        data = ssl.PEM_cert_to_DER_cert(cert.decode())
        if hashlib.sha1(data).hexdigest().upper() != hashes[0].decode().upper():
            continue
        subject = subprocess.check_output(["openssl", "x509", "-noout", "-subject", "-nameopt", "multiline"], input=cert)
        match = re.search(rb"(?:organizationalUnitName|OU)\s*=\s*([A-Z0-9]{10})\b", subject)
        if match:
            return match[1].decode()
    raise SystemExit("未能确认签名证书对应的团队。")


def inspect(product, expected, identity, udid):
    run("codesign", "--verify", "--strict", "--deep", product)
    info = plistlib.loads((product/"Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == expected, "应用标识不一致。")
    profile = plistlib.loads(run("security", "cms", "-D", "-i", product/"embedded.mobileprovision"))
    require(identity in profile["TeamIdentifier"] and profile["Entitlements"]["application-identifier"].endswith("." + expected),
            "签名标识与安装目标不一致。")
    require(udid and udid in profile.get("ProvisionedDevices", []), "开发签名未覆盖目标设备，请检查 Xcode 配对。")
    expiration = profile["ExpirationDate"].replace(tzinfo=datetime.timezone.utc).astimezone()
    require(expiration > datetime.datetime.now().astimezone(), "开发签名已过期。")
    print(info["CFBundleDisplayName"], info["CFBundleShortVersionString"], "· 签名有效至", expiration.strftime("%Y-%m-%d %H:%M %Z"), flush=True)
    return info


def current(udid, expected):
    apps = device("device", "info", "apps", "--device", udid, "--bundle-id", expected, timeout=35)["apps"]
    if not apps:
        return None
    require(len(apps) == 1 and apps[0].get("bundleIdentifier") == expected, "无法确定设备上的应用标识。")
    return apps[0].get("version"), apps[0].get("bundleVersion")


def version(info):
    return info["CFBundleShortVersionString"], info["CFBundleVersion"]


def installed(udid, expected, info):
    return current(udid, expected) == version(info)


def check_upgrade(before, after):
    if before is None:
        return
    def numbers(parts):
        require(all(re.fullmatch(r"\d+(?:\.\d+)*", text or "") for text in parts), "无法比较版本，请在 Xcode 核实设备版本。")
        return tuple(tuple(map(int, text.split("."))) for text in parts)
    require(numbers(before) <= numbers(after), "设备版本更新，已跳过安装，避免降级。")


def install(udid, product, expected, info):
    check_upgrade(current(udid, expected), version(info))
    print("正在安装", info["CFBundleDisplayName"], flush=True)
    device("device", "install", "app", "--device", udid, product, timeout=180)
    require(installed(udid, expected, info), "未能回读新版本，请在 Xcode 检查安装状态。")
    print("已从设备回读版本", info["CFBundleShortVersionString"], "构建", info["CFBundleVersion"], flush=True)


def update_watch(udid, info):
    # A paired Watch can be asleep or disconnected. Ask Xcode to establish
    # its own tunnel before deciding whether an installation is necessary.
    try:
        before = current(udid, watch_id)
    except SystemExit as reason:
        raise SystemExit("未读到版本，未改动手表。请解锁手表并靠近 Mac，确认 Wi-Fi 已开启、"
                         "两者网络可互通。Xcode 连上后可单独运行 Jarvis-Watch-Update.command。"
                         f"\n{reason}") from None
    if before != version(info):
        install(udid, companion, watch_id, info)
    print("手表已核验 Jarvis 随行", *version(info))


def companion_record(udid, recent=120, since=0, *, relay=False):
    """Only boolean connectivity, capabilities and companion version from the local sign check."""
    name = "relay-check.json" if relay else "companion-check.json"
    with tempfile.TemporaryDirectory(dir=output) as temp:
        dest = Path(temp) / "status.json"
        r = subprocess.run(["xcrun", "devicectl", "device", "copy", "from", "--device", udid,
                            "--domain-type", "appDataContainer", "--domain-identifier", bundle,
                            "--source", "Library/Caches/" + name, "--destination", dest,
                            "--timeout", "12"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if r.returncode or not dest.is_file() or dest.stat().st_size > 1024:
            return None
        record = json.loads(dest.read_bytes())
        if record.get("timestamp", 0) < since or abs(record.get("timestamp", 0)-time.time()) > recent:
            return None
        return record


def watch_status(record, pair_version, since=0):
    """A WatchConnectivity state change may still carry an earlier app version."""
    if not record:
        return "没有收到随行版状态。若尚未安装，请在 Mac 运行 Jarvis-Watch-Update.command 核对并直装。"
    seen = record.get("version")
    if not isinstance(seen, str) or not re.fullmatch(r"\d+(?:\.\d+){0,3} \(\d+(?:\.\d+){0,2}\)", seen):
        seen = None
    last = f"上次回报版本 {seen}。" if seen else ""
    timestamp = record.get("timestamp", 0)
    if timestamp < since or abs(timestamp - time.time()) > 120:
        when = datetime.datetime.fromtimestamp(timestamp).strftime("%m-%d %H:%M")
        return f"仅有 {when} 的历史状态。{last}本次尚未核实表上版本。"
    if not record.get("paired"):
        return "iPhone 当前没有配对的 Apple Watch。"
    if not record.get("installed"):
        return f"iPhone 未检测到随行版。{last}个人开发版请在 Mac 运行 Jarvis-Watch-Update.command 直接安装到手表。"
    expected = f"{pair_version[0]} ({pair_version[1]})"
    if seen and seen != expected:
        return f"{last}与 iPhone 的 {expected} 不一致。请核对更新，支持用 Jarvis-Watch-Update.command 只更新手表。"
    if not seen or not record.get("reachable"):
        return f"iPhone 检测到随行版。{last}请抬腕打开「Jarvis 随行」并刷新，再确认本次连接。"
    return f"iPhone 报告随行版可连接，回报版本匹配 {expected}。"


def launch(udid, *, fresh=False):
    state = device("device", "info", "lockState", "--device", udid)
    if state.get("passcodeRequired"):
        print("iPhone 已安装，当前锁屏。解锁后可以直接打开 Jarvis，或用 --launch 再次检测，无需重装。")
        return False
    # iOS delivers diagnostic launch arguments only to a new process.
    options = ["--terminate-existing"] if fresh else []
    device("device", "process", "launch", "--device", udid, *options, bundle, "--", "--check-companion", timeout=45)
    print("Jarvis 已在 iPhone 上启动。")
    return True


def check_pair(udid, watch):
    """Local test of the installed pair. No installation, pairing changes, or agent commands."""
    pair_version = current(udid, bundle)
    require(pair_version, "未检测到手机版 Jarvis。")
    check_upgrade(pair_version, pair_version)
    print("iPhone 已安装 Jarvis", *pair_version, flush=True)
    print("检测会重新打开手机版 Jarvis。请保持 iPhone 解锁并连接 Mac，不改配对，不操作真实会话。", flush=True)
    wait_until = time.monotonic() + 90
    while device("device", "info", "lockState", "--device", udid).get("passcodeRequired"):
        require(time.monotonic() < wait_until, "iPhone 仍在锁屏。解锁后双击本入口即可重试。")
        time.sleep(3)
    started = time.time() - 2
    require(launch(udid, fresh=True), "尚未启动检测。")
    if watch["connectionProperties"].get("tunnelState") == "connected":
        watch_udid = watch["hardwareProperties"]["udid"]
        try:
            installed_watch = current(watch_udid, watch_id)
        except SystemExit:
            installed_watch = None
        if installed_watch:
            require(installed_watch == pair_version, "手机和手表版本不一致，请先核对安装状态。")
            print("手表安装版本匹配。正在打开 Jarvis 随行…", flush=True)
            try:
                device("device", "process", "launch", "--device", watch_udid, watch_id, timeout=12)
            except SystemExit:
                print("Mac 当前无法直接打开手表应用，将通过 iPhone 核对。")
    print("若手表没有自动打开，请抬腕打开「Jarvis 随行」并点刷新。", flush=True)
    expected = f"{pair_version[0]} ({pair_version[1]})"
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        time.sleep(2)
        report = companion_record(udid, since=started)
        if not report or not report.get("paired") or not report.get("installed"):
            continue
        if report.get("reachable") and report.get("version") == expected:
            print(watch_status(report, pair_version, started))
            print("可点手机「先体验一下」试一次允许或拒绝，无需连接真实 Mac 会话。")
            return
    raise SystemExit(watch_status(companion_record(udid, recent=86400), pair_version, started))


def main():
    require((project/"project.pbxproj").is_file(), "请将本入口保留在项目的 scripts 或 dist 目录。")
    mode = sys.argv[1:] or ["--install"]
    require(len(mode) == 1 and mode[0] in ("--install", "--sign", "--verify", "--watch", "--launch", "--check"), "参数无效。")
    output.mkdir(mode=0o700, parents=True, exist_ok=True)
    devices = device("list", "devices")["devices"]
    watch = target(devices, "appleWatch")
    require(watch, "请在 Xcode 确认一块已配对的实体 Apple Watch。")
    watch_udid = watch["hardwareProperties"]["udid"]
    if mode == ["--check"]:
        phone = target(devices, "iPhone")
        require(phone, "请连接一台已配对的 iPhone。")
        check_pair(phone["hardwareProperties"]["udid"], watch)
        return
    identity = team()
    if mode == ["--watch"]:
        wrist = inspect(companion, watch_id, identity, watch_udid)
        require(wrist.get("WKCompanionAppBundleIdentifier") == bundle, "随行版本的手机标识不匹配。")
        phone = target(devices, "iPhone")
        require(phone and installed(phone["hardwareProperties"]["udid"], bundle, wrist), "请先连接已安装同版本的 iPhone。")
        update_watch(watch_udid, wrist)
        return
    phone = target(devices, "iPhone")
    require(phone and phone["deviceProperties"].get("developerModeStatus") == "enabled", "请用数据线连接一台已开启开发者模式的 iPhone。")
    udid = phone["hardwareProperties"]["udid"]
    if mode in (["--install"], ["--sign"]):
        print("正在为已连接的 iPhone、实时活动和 Jarvis 随行请求开发签名。", flush=True)
        run("xcodebuild", "-quiet", "-project", project, "-scheme", "JarvisMobile", "-configuration", "Release",
            "-derivedDataPath", output/"DerivedData", "-destination", "platform=iOS,id=" + udid,
            "-destination-timeout", "80", "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration",
            "MOBILE_PUSH=NO", "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) LOCAL_SIGN_CHECK",
            "DEVELOPMENT_TEAM=" + identity, "CODE_SIGN_STYLE=Automatic", "build", seconds=480)
    info = inspect(app, bundle, identity, udid)
    widget = inspect(app/"PlugIns/IslandActivity.appex", bundle+".activity", identity, udid)
    wrist = inspect(companion, watch_id, identity, watch_udid)
    for key in ("CFBundleVersion","CFBundleShortVersionString"):
        require(info[key] == widget[key] == wrist[key], "三个组件版本不一致。")
    require(info.get("NSSupportsLiveActivities") and info.get("JarvisPush") == "NO" and
            wrist.get("WKCompanionAppBundleIdentifier") == bundle and not wrist.get("WKWatchOnly"),
            "实时活动、手表或签名模式不一致。")
    if mode == ["--sign"]:
        return
    if mode == ["--install"]:
        install(udid, app, bundle, info)
    else:
        require(installed(udid, bundle, info), "iPhone 尚未安装当前版本。")
        print("iPhone 版本已核实。")
    started = time.time() - 1
    if mode in (["--install"], ["--launch"]) and launch(udid):
        time.sleep(3)
        status = companion_record(udid, since=started, relay=True)
        if status and status.get("online"):
            print("iPhone 已解密 Mac 的最新快照。")
            if not status.get("tasks"):
                print("需要发起任务时，在 Mac 设置的 iPhone 页点「全部授权并记住…」。")
    if mode == ["--install"]:
        update_watch(watch_udid, wrist)
    elif watch["connectionProperties"].get("tunnelState") == "connected":
        if installed(watch_udid, watch_id, wrist):
            print("已在手表回读 Jarvis 随行", *version(wrist))
        else:
            print("手表还未安装匹配版本。连接后使用 --watch 可只补装随行版。")
    else:
        since = started if mode == ["--launch"] else 0
        print(watch_status(companion_record(udid, recent=86400), version(info), since))


if __name__ == "__main__":
    main()
