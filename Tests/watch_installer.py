"""Local release checks with simulated device inventory. Never call Xcode or a device."""
from contextlib import redirect_stdout
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from io import StringIO
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import time
from unittest.mock import patch

entry = Path(__file__).resolve().parents[1] / "scripts/Jarvis-Mobile-Install.command"
loader = SourceFileLoader("installer", str(entry))
installer = module_from_spec(spec_from_loader(loader.name, loader))
loader.exec_module(installer)
current = ("0.9.0", "13")
now = time.time()
record = dict(version="0.9.0 (13)", timestamp=now, paired=True, installed=True, reachable=True)


def report_checks():
    for changes, expected in [
        ({}, "回报版本匹配"),
        (dict(reachable=False), "抬腕"),
        (dict(paired=False), "没有配对"),
        (dict(installed=False), "未检测到"),
        (dict(installed=False, version="0.8.0 (12)"), "未检测到"),
        (dict(version="0.8.0 (12)"), "不一致"),
        (dict(version=None), "抬腕"),
        (dict(timestamp=now - 500), "历史"),
        (dict(timestamp=now + 500), "历史"),
        (dict(version="Fake\nVersion"), "抬腕"),
    ]:
        result = installer.watch_status({**record, **changes}, current)
        assert expected in result and "Fake" not in result
        assert not changes or "回报版本匹配" not in result
    assert "历史" in installer.watch_status(record, current, now + 1)
    assert "没有收到" in installer.watch_status(None, current)
    for sample in [None, {**record, "installed": False}]:
        hint = installer.watch_status(sample, current)
        assert "Jarvis-Watch-Update.command" in hint and "可用 App" not in hint
    # An Xcode tunnel failure needs its own instructions. It cannot distinguish
    # a missing app from an installed watch that is simply offline.
    calls = []
    def unavailable(*args):
        calls.append(args)
        raise SystemExit("连接超时")
    with patch.object(installer, "current", unavailable), patch.object(installer, "install") as write:
        try:
            installer.update_watch("watch", {})
        except SystemExit as reason:
            assert "未改动手表" in str(reason) and "Wi-Fi" in str(reason)
        else:
            raise AssertionError("An unreachable watch was reported as installed")
        assert calls == [("watch", installer.watch_id)] and not write.called


def launch_checks():
    # Only an explicit pair check should relaunch the phone with new arguments.
    for locked in (True, False):
        for fresh in (True, False):
            with patch.object(installer,"device",return_value={"passcodeRequired":locked}) as device, \
                    redirect_stdout(StringIO()):
                assert installer.launch("phone",fresh=fresh) == (not locked)
                assert device.call_count == (1 if locked else 2)
                if not locked:
                    call = device.call_args[0]
                    assert ("--terminate-existing" in call) == fresh
                    assert call[-3:] == (installer.bundle, "--", "--check-companion")


def update_check(watch, expected, phone=current, offline=False):
    installed = {"watch": watch, "phone": phone}
    writes = []

    def fixture(kind, udid):
        return {"hardwareProperties": dict(udid=udid, deviceType=kind, reality="physical"),
                "connectionProperties": dict(pairingState="paired", tunnelState="connected")}

    def read(udid, bundle):
        if offline and udid == "watch":
            raise SystemExit("offline")
        assert (udid, bundle) in [("watch", installer.watch_id), ("phone", installer.bundle)]
        return installed[udid]

    def device(*args, **kwargs):
        if args == ("list", "devices"):
            return {"devices": [fixture("iPhone", "phone"), fixture("appleWatch", "watch")]}
        assert args == ("device", "install", "app", "--device", "watch", installer.companion)
        writes.append(args)
        installed["watch"] = current

    info = dict(CFBundleDisplayName="fixture", CFBundleShortVersionString=current[0],
                CFBundleVersion=current[1], WKCompanionAppBundleIdentifier=installer.bundle)
    with TemporaryDirectory() as temp, patch.object(sys, "argv", ["check", "--watch"]), \
            patch.multiple(installer, device=device, current=read, output=Path(temp),
                           team=lambda: "fixture", inspect=lambda *args: info), redirect_stdout(StringIO()):
        try:
            installer.main()
            outcome = "install" if writes else "unchanged"
        except SystemExit:
            outcome = "blocked"
        assert outcome == expected and len(writes) == int(expected == "install")


def install_with_sleeping_watch():
    # --install should try Xcode once even if the original inventory said the
    # Watch was disconnected. Never treat installation on iPhone as sufficient.
    devices = [
        dict(hardwareProperties=dict(udid=udid, deviceType=kind, reality="physical"),
             connectionProperties=dict(pairingState="paired", tunnelState=tunnel),
             deviceProperties=dict(developerModeStatus="enabled"))
        for udid, kind, tunnel in [("phone", "iPhone", "connected"), ("watch", "appleWatch", "disconnected")]
    ]
    info = dict(CFBundleShortVersionString=current[0], CFBundleVersion=current[1],
                WKCompanionAppBundleIdentifier=installer.bundle, NSSupportsLiveActivities=True, JarvisPush="NO")
    with TemporaryDirectory() as temp, patch.object(sys, "argv", ["check", "--install"]), \
            patch.multiple(installer, output=Path(temp), team=lambda: "fixture",
                           run=lambda *a, **kw: None, device=lambda *a: dict(devices=devices),
                           inspect=lambda *a: info, launch=lambda *a: False), \
            patch.object(installer, "install") as install, patch.object(installer, "update_watch") as direct, \
            redirect_stdout(StringIO()):
        installer.main()
        install.assert_called_once_with("phone", installer.app, installer.bundle, info)
        direct.assert_called_once_with("watch", info)


with patch.object(installer, "run", side_effect=AssertionError("No Xcode calls")):
    report_checks()
    install_with_sleeping_watch()
    update_check(("0.8.0", "12"), "install")
    update_check(None, "install")
    update_check(current, "unchanged")
    update_check(("0.10.1", "1"), "blocked")
    update_check(("0.9.0", "14"), "blocked")
    update_check(("invalid", "1"), "blocked")
    update_check(None, "blocked", phone=("0.8.0", "12"))
    update_check(("0.8.0", "12"), "blocked", offline=True)
launch_checks()
print("✓ Watch · status and connection guidance, 4 diagnostic launch and 9 mock upgrade paths")
