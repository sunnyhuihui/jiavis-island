#!/usr/bin/env python3
"""Isolated iOS/watchOS simulator checks. No Apple account, personal sessions or real devices."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess as sp
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
QA = ROOT / ".build/phone-qa"
DERIVED = QA / "BuildMobile"
APP = "app.jiavis.island.mobile"
PRODUCT = DERIVED / "Build/Products/Debug-iphonesimulator/JarvisMobile.app"
WATCH = APP + ".watchkitapp"
BUNDLES = {"phone": APP, "watch": WATCH}
SIM = ["xcrun", "simctl"]


def read(*argv):
    return sp.check_output(argv, text=True).strip()


def simulators(phone):
    pairs = json.loads(read(*SIM, "list", "pairs", "-j"))["pairs"].values()
    if phone:
        pair = next((p for p in pairs if p["phone"]["udid"] == phone), None)
    else:
        pair = next((p for p in pairs if p["phone"]["name"] == "Jarvis Mobile QA · Phone"), None)
    if pair:
        if not all(pair[k]["name"].startswith(("Jarvis Mobile", "Jarvis QA")) for k in BUNDLES):
            raise SystemExit("Only dedicated Jarvis simulator pairs are accepted")
        ids = {k: pair[k]["udid"] for k in BUNDLES}
    elif phone:
        raise SystemExit("No matching paired simulator")
    else:
        types = read(*SIM, "list", "devicetypes")
        def create(label, candidates):
            device = next(d for d in candidates if "." + d + ")" in types)
            return read(*SIM, "create", "Jarvis Mobile QA · " + label, "com.apple.CoreSimulator.SimDeviceType." + device)
        ids = {"phone": create("Phone", ["iPhone-Duo", "iPhone-18-Pro", "iPhone-17-Pro", "iPhone-16-Pro"]),
               "watch": create("Watch", ["Apple-Watch-Series-12-46mm", "Apple-Watch-Series-11-46mm", "Apple-Watch-Series-10-46mm"])}
        read(*SIM, "pair", ids["watch"], ids["phone"])
    for device in ids.values():
        status = sp.run([*SIM, "bootstatus", device, "-b"], stdout=sp.PIPE, stderr=sp.STDOUT, timeout=240)
        # Some Xcode runtimes fail an optional migration on a new device.
        # A working SpringBoard and running UI tests are required either way.
        if status.returncode:
            if "com.apple." not in read(*SIM, "listapps", device):
                raise SystemExit("Simulator boot failed")
            print("Simulator reported a migration issue. Checking launch and UI directly.")
    return ids


def wait_for(check, seconds, label):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if check():
            return
        time.sleep(0.15)
    raise RuntimeError("Timeout waiting for " + label)


def docs(ids, kind):
    return Path(read(*SIM, "get_app_container", ids[kind], BUNDLES[kind], "data")) / "Documents"


def dump(path, data):
    temp = path.with_suffix(".writing")
    temp.write_bytes(data)
    temp.replace(path)


def packet_link(phone, watch):
    """Replace just WCSession delivery for simulators with no appconduit service."""
    for src, dst, name in [(phone, watch, "context"), (watch, phone, "request"), (phone, watch, "response")]:
        pending = src / name
        if not pending.is_file() or not dst.is_dir():
            continue
        buf = pending.read_bytes()
        if len(buf) > 60000:
            raise ValueError("oversized simulator message")
        dump(dst / name, buf)
        if name != "context":
            pending.unlink()
        elif pending.read_bytes() == buf:
            pending.unlink(missing_ok=True)


def build(ids, kind, tests=None, bridge=None):
    scheme, target = ("JarvisMobile", "MobileUITests") if kind == "phone" else ("JarvisCompanion", "CompanionUITests")
    cmd = ["xcodebuild", "-quiet", "-project", "Mobile/JarvisMobile.xcodeproj", "-scheme", scheme,
           "-derivedDataPath", DERIVED, "-configuration", "Debug", "-destination", "id=" + ids[kind],
           "-parallel-testing-enabled", "NO"]
    with tempfile.TemporaryDirectory(dir=QA) as temp:
        result = Path(temp) / "run.xcresult"
        if tests:
            cmd.extend(["test-without-building", "-resultBundlePath", result])
            cmd.extend("-only-testing:" + target + "/" + target + "/" + test for test in tests)
        else:
            cmd.append("build-for-testing")
        print(scheme, ", ".join(tests or ["build-for-testing"]), flush=True)
        if tests:
            # A previous background launch, e.g. for inspecting the Live Activity,
            # can still own the process without the new XCTest launch arguments.
            sp.run([*SIM, "terminate", ids[kind], BUNDLES[kind]], stdout=sp.DEVNULL, stderr=sp.DEVNULL)
        with sp.Popen(cmd) as task:
            if bridge:
                phone, watch = bridge
                def relay():
                    nonlocal watch
                    if not watch.is_dir():
                        try:
                            watch = docs(ids, "watch")
                        except sp.CalledProcessError:
                            return task.poll() is not None
                    try:
                        packet_link(phone, watch)
                    except FileNotFoundError:
                        pass  # Xcode changes the install directory while launching the target
                    return task.poll() is not None
                wait_for(relay, 150, "watch UI tests")
            rc = task.wait(timeout=270)
        if rc:
            saved = QA / (scheme + "-" + str(time.time_ns()) + ".xcresult")
            if result.exists():
                shutil.move(str(result), saved)
                print("Failure details", saved)
            raise SystemExit(rc)
        if tests:
            summary = json.loads(read("xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result))
            if summary["passedTests"] != len(tests) or summary["failedTests"] or summary["skippedTests"]:
                raise RuntimeError("Incomplete UI test run: " + summary["result"])
            print("PASS", scheme, len(tests), "UI tests", flush=True)


def task_list(ids):
    """Exercise the real phone projection, Watch UI and approval handler offline."""
    sp.run([*SIM, "install", ids["phone"], PRODUCT], check=True)
    sp.run([*SIM, "install", ids["watch"], PRODUCT/"Watch/JarvisCompanion.app"], check=True)
    phone, watch = docs(ids, "phone"), docs(ids, "watch")
    for folder in (phone, watch):
        for name in ("context", "request", "response"):
            (folder/name).unlink(missing_ok=True)
    read(*SIM, "launch", "--terminate-running-process", ids["phone"], APP, "--demo", "--fixture", "--packet-test")
    try:
        wait_for(lambda: (phone/"context").exists(), 25, "phone projection")
        build(ids, "watch", ["testTaskList"], bridge=(phone, watch))
    finally:
        sp.run([*SIM, "terminate", ids["phone"], APP], stdout=sp.DEVNULL, stderr=sp.DEVNULL)


def session(ids, mode):
    """Create one private, short-lived account, then revoke even on a UI test failure."""
    program = Path(read("swift", "build", "--show-bin-path")) / "jiavis-island"
    folder = Path(tempfile.mkdtemp(prefix="exchange.", dir=QA))
    profile = folder / "profile.json"
    def admin(command):
        sp.run([sys.executable, "-B", "Relay/profile.py", command, profile], check=True)
    peer = None
    try:
        admin("enroll")
        env = dict(os.environ, JIAVIS_MOBILE_QA=str(folder))
        if mode == "mac":
            sp.run([program, "--phone-qa"], env=env, check=True, timeout=115)
            return
        sp.run([*SIM, "install", ids["phone"], PRODUCT], check=True)
        sp.run([*SIM, "install", ids["watch"], PRODUCT/"Watch/JarvisCompanion.app"], check=True)
        phone, watch = docs(ids, "phone"), docs(ids, "watch")
        for directory in (phone, watch):
            directory.mkdir(parents=True, exist_ok=True)
            for name in ["request", "context", "response", "qa.json", "pair.txt"]:
                (directory/name).unlink(missing_ok=True)
        log = folder / "peer.log"
        with log.open("w") as stream:
            peer = sp.Popen([program, "--phone-qa", "--simulator"], env=env, stdout=stream, stderr=sp.STDOUT)
        wait_for(lambda: (folder/"pair.txt").exists(), 25, "isolated Mac invitation")
        dump(phone/"pair.txt", (folder/"pair.txt").read_bytes())
        if mode == "phone":
            build(ids, "phone", ["testRelay"])
        else:
            args = ["--packet-test"] if mode == "packets" else []
            read(*SIM, "launch", "--terminate-running-process", ids["phone"], APP, "--reset-qa", "--fixture", *args)
            def state():
                return json.loads((phone/"qa.json").read_text()) if (phone/"qa.json").is_file() else {}
            wait_for(lambda: state().get("paired") and state().get("tasks", 0) >= 3, 38, "paired phone and pending card")
            if state().get("live") != 1:
                raise RuntimeError("Live Activity not created. Check simulator permissions or user preference.")
            sample = folder/"test.apns"
            sample.write_text(json.dumps({"aps": {"alert": {"title": "Jarvis", "body": "确认测试"}, "content-available": 1}}))
            read(*SIM, "push", ids["phone"], APP, sample)
            wait_for(lambda: state().get("notifications", 0) > 0, 12, "simulated remote notification callback")
            print("PASS iOS activation, Live Activity and simulated notification", flush=True)
            if mode == "packets":
                print("Using the simulator packet transport. This does not verify Bluetooth or WCSession.", flush=True)
                build(ids, "watch", ["testPacketBridge"], bridge=(phone, watch))
            else:
                build(ids, "watch", ["testRelay"])
        (folder/"finish").touch()
        peer.wait(timeout=20)
        lines = log.read_text()
        for word in ("Codex Hook allow", "Claude Hook deny", "privacy disconnect"):
            if word not in lines or peer.returncode:
                raise RuntimeError("Missing Mac verification: " + word)
            print("PASS", mode, "→ Mac", word)
    finally:
        try:
            if peer and peer.poll() is None:
                peer.terminate()
                peer.wait(timeout=15)
            if mode != "mac":
                for kind in BUNDLES:
                    sp.run([*SIM, "terminate", ids[kind], BUNDLES[kind]], stdout=sp.DEVNULL, stderr=sp.DEVNULL)
                    try:
                        container = docs(ids, kind)
                        for name in ["request", "context", "response", "pair.txt"]:
                            (container/name).unlink(missing_ok=True)
                    except sp.CalledProcessError:
                        pass
        finally:
            if profile.exists():
                admin("revoke")
            shutil.rmtree(folder)


def main():
    os.chdir(ROOT)
    os.umask(0o077)
    QA.mkdir(parents=True, exist_ok=True)
    parser = argparse.ArgumentParser()
    parser.add_argument("--phone", help="dedicated Jarvis iOS simulator UDID")
    parser.add_argument("--relay", choices=["mac", "phone", "packets", "native", "all"],
                        help="explicitly exercise the authorized private deployment via SSH")
    parser.add_argument("--built", action="store_true", help="reuse freshly built test targets")
    args = parser.parse_args()
    modes = ["mac", "phone", "packets"] if args.relay == "all" else [args.relay]
    ids = {} if modes == ["mac"] else simulators(args.phone)
    if not args.built:
        if args.relay:
            sp.run(["swift", "build"], check=True)
        for kind in ids:
            build(ids, kind)
    if not args.relay or args.relay == "all":
        build(ids, "phone", ["testWelcomeAndApproval", "testDenyIsFinal", "testTranscriptAndCancelStop", "testAttachmentAndResume", "testSelectAgentAndCreate", "testStartSeparately", "testReturnFromHome", "testShortcutsAndIslandSwitch"])
        build(ids, "watch", ["testShell"])
        task_list(ids)
    if args.relay:
        for mode in modes:
            session(ids, mode)


if __name__ == "__main__":
    main()
