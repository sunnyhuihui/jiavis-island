#!/usr/bin/env python3
"""Build a disposable Finder prototype. Never install, enable an extension or change TCC."""
from pathlib import Path
import argparse
import itertools
import json
import os
import plistlib
import re
import shutil
import subprocess as sp
import tempfile

os.umask(0o077)
root = Path(__file__).resolve().parents[1]
os.chdir(root)
os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
work = root / ".build/FinderLab.noindex"
work.mkdir(exist_ok=True, parents=True)
bundle = "app.jiavis.island.finderlab"
shared = ["-D","FINDER_EXTENSION",*sorted(Path("Sources/IslandCore").glob("Finder*.swift")),
          "Sources/JiavisIsland/FinderNewMenu.swift"]
target = os.uname().machine + "-apple-macosx13.0"

def run(*args):
    sp.run(args, check=True)

def put(info, file):
    file.write_bytes(plistlib.dumps(info))

def team_for(identity):
    # Inspect a local signature. No account changes or App ID registration.
    with tempfile.TemporaryDirectory(dir=work) as d:
        binary = Path(d) / "test"
        sp.run(["xcrun","clang","-x","c","-","-o",binary], input=b"int main(void) {return 0;}",check=True)
        run("codesign", "--force", "--sign", identity, "--timestamp=none", binary)
        report = sp.check_output(["codesign", "-dv", binary], stderr=sp.STDOUT)
        match = re.search(rb"TeamIdentifier=([A-Z0-9]{10})\b", report)
        if not match:
            raise SystemExit("The extension and host need the same Apple Development or Developer ID team.")
        return match[1].decode()

def sign(app, sandbox):
    entitlements = {"com.apple.security.application-groups": [group]}
    if sandbox:
        entitlements["com.apple.security.app-sandbox"] = True
    else:
        entitlements["com.apple.security.automation.apple-events"] = True
    config = work / ("extension.plist" if sandbox else "host.plist")
    put(entitlements,config)
    run("codesign","--force","--sign",identity,"--options","runtime","--timestamp=none","--entitlements",config,app)
    run("codesign","--verify","--strict","--deep",app)

def check():
    command = work / "check"
    run("swiftc","-parse-as-library","-target",target,"-framework","FinderSync",*shared,
        "Finder/Extension/IslandFinder.swift","Finder/Checks/ChannelProbe.swift","-o",command)
    binaries = {}
    for name in ["host","peer"]:
        app = work / (name + ".app")
        path = app / "Contents/MacOS"
        path.mkdir(exist_ok=True,parents=True)
        binaries[name] = path / name
        shutil.copy2(command,binaries[name])
        put({"CFBundleIdentifier":bundle+".checks."+name,"CFBundleName":"Island QA "+name,
             "CFBundleExecutable":name,"CFBundlePackageType":"APPL","CFBundleVersion":"1","LSUIElement":True},
            app/"Contents/Info.plist")
        sign(app,name=="peer")
    # The sandbox peer must not have write access to the target. Only pass
    # its path, just as Finder would, and verify that the host writes there.
    folder = Path(tempfile.mkdtemp(prefix="Jarvis Finder Check ",dir=Path.home()))
    try:
        with sp.Popen([binaries["host"],"host",group,folder]) as host:
            try:
                run(binaries["peer"],"peer",group,folder)
                if host.wait(timeout=10):
                    raise SystemExit("Host failed")
            finally:
                if host.poll() is None:
                    host.terminate()
    finally:
        folder.rmdir()

def verify(app):
    # Use OS-temporary storage and a separate preferences file on each launch.
    # App-group communication is tested separately by --check.
    with tempfile.TemporaryDirectory(prefix="island-finder-") as d:
        dest = Path(d)
        config = dest / "ui-data/Finder.json"
        status = dest / "status.json"
        def launch(*extra):
            status.unlink(missing_ok=True)
            # Exercise Launch Services for the initial UI check. Subsequent
            # preference checks need a new process each time, with a real exit
            # status, not a reference to a just-exited app in Launch Services.
            command = (["open","-g","-W",app,"--args"] if "--display-check" in extra
                       else [app / "Contents/MacOS/jiavis-island"])
            sp.run([*command,"--capture",dest,*extra],check=True,timeout=25)
            result = json.loads(status.read_bytes())
            return result["options"],result["bar"],result["menu"]
        if launch("--sample-check","--display-check") != (True,True,True) or not (dest/"finder-example.png").exists():
            raise SystemExit("First use or menu exercise failed")
        displays = json.loads((dest/"displays.json").read_bytes())
        if displays["positions"] < 1 or displays["dragSamples"] < 48 or displays["maxError"] > 1:
            raise SystemExit("No available display or strip misaligned")
        print("PASS example display geometry",displays)
        for master,bar,new in itertools.product([False,True],repeat=3):
            expected = dict(enabled=master,address=bar,newFile=new)
            config.write_text(json.dumps(expected))
            if launch() != (master,master and bar,master and new) or json.loads(config.read_bytes()) != expected:
                raise SystemExit("A switch state was lost on restart")
        for previous,expected in [('{"address":false}',(True,False,True)),
                                  ('{"enabled":false,"newFile":false}',(False,False,False)),
                                  ('{',(False,False,False))]:
            config.write_text(previous)
            if launch() != expected or config.read_text() != previous:
                raise SystemExit("Legacy/corrupt preference handling failed")
        print("PASS 12 cold launches · first use, example, 8 switch states, two upgrades, damaged file")

def build():
    running = sp.run(["pgrep","-f","^"+re.escape(str(work / "Jarvis Island.app"))+"/Contents/MacOS/jiavis-island"],
                     stdout=sp.DEVNULL)
    if running.returncode == 0:
        raise SystemExit("Quit the Finder prototype from its menu bar item before rebuilding. Leave the main app running.")
    run("swift","build","--product","jiavis-island")
    products = Path(sp.check_output(["swift","build","--show-bin-path"],text=True).strip())
    name = "Jarvis Island.app"
    with tempfile.TemporaryDirectory(dir=work) as stage:
        app = Path(stage)/name
        ext = app/"Contents/PlugIns/JarvisFinder.appex"
        for b in [app,ext]:
            (b/"Contents/MacOS").mkdir(parents=True)
        res = app/"Contents/Resources"
        res.mkdir()
        shutil.copytree("Resources/FinderTemplates",res/"FinderTemplates")
        shutil.copytree("Resources/Jarvis01",res/"Jarvis01")
        shutil.copy2(products/"jiavis-island",app/"Contents/MacOS/jiavis-island")
        info = plistlib.loads(Path("Resources/Info.plist").read_bytes())
        info.pop("CFBundleIconFile",None)
        info.update(CFBundleIdentifier=bundle,CFBundleName="Jarvis Island · 访达原型",
                    CFBundleDisplayName="Jarvis Island · 访达原型",CFBundleShortVersionString="0.9.0",
                    CFBundleVersion="13", JarvisFinderGroup=group, JarvisFinderLab=True,
                    NSAppleEventsUsageDescription="点击路径后只在当前访达窗口或标签页跳转，不访问其他应用。")
        put(info,app/"Contents/Info.plist")
        put({"CFBundleIdentifier":bundle+".menus","CFBundleName":"Jarvis 新建文件",
             "CFBundleExecutable":"JarvisFinder","CFBundlePackageType":"XPC!",
             "CFBundleVersion":info["CFBundleVersion"],"CFBundleShortVersionString":info["CFBundleShortVersionString"],
             "LSMinimumSystemVersion":"13.0","JarvisFinderGroup":group,
             "NSExtension":{"NSExtensionPointIdentifier":"com.apple.FinderSync","NSExtensionPrincipalClass":"IslandFinder"}},
            ext/"Contents/Info.plist")
        run("swiftc","-parse-as-library","-application-extension","-target",target,"-Xlinker","-e","-Xlinker",
            "_NSExtensionMain","-framework","FinderSync",*shared,"Finder/Extension/IslandFinder.swift",
            "-o",ext/"Contents/MacOS/JarvisFinder")
        sign(ext,True)
        sign(app,False)
        dest = work/name
        if dest.exists():
            prior = plistlib.loads((dest/"Contents/Info.plist").read_bytes())
            if prior.get("CFBundleIdentifier") != bundle or dest.is_symlink():
                raise SystemExit("Unexpected lab bundle, left unchanged")
            dest.rename(Path(stage)/"previous.app")
        app.rename(dest)
        print("Built",dest)
        return dest

if __name__ == "__main__":
    cli = argparse.ArgumentParser()
    mode = cli.add_mutually_exclusive_group()
    mode.add_argument("--check",action="store_true",help="test a separately signed sandboxed extension peer only")
    mode.add_argument("--verify",action="store_true",help="build and exercise the lab with disposable settings")
    args = cli.parse_args()
    identity = os.environ.get("SIGNING_IDENTITY","Apple Development")
    group = team_for(identity) + "." + bundle + (".checks" if args.check else "")
    if args.check:
        check()
    else:
        app = build()
        if args.verify:
            verify(app)
