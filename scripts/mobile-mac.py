#!/usr/bin/env python3
"""Keep the user's installed Mac version, plist, and prior release artifacts intact."""
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess as sp
import tempfile

os.chdir(Path(__file__).resolve().parents[1])
root = Path.cwd()
out = root / "dist/Jarvis-Mobile.noindex"
out.mkdir(parents=True, exist_ok=True)
app = out / "Jarvis Island.app"
project = Path("Mobile/JarvisMobile.xcodeproj/project.pbxproj").read_text()
version = re.search(r"MARKETING_VERSION = ([0-9.]+);", project)[1]
build = re.search(r"CURRENT_PROJECT_VERSION = (\d+);", project)[1]
(root/".build").mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(prefix="mobile-release.",dir=root/".build") as directory:
    stage = Path(directory)
    for folder in ["Finder","Resources","Sources","scripts","integrations","Tests/IslandCoreTests"]:
        shutil.copytree(folder,stage/folder,ignore=shutil.ignore_patterns("__pycache__","*.pyc",".DS_Store"))
    for f in ["Package.swift","LICENSE"]:
        shutil.copyfile(f,stage/f)
    plist = stage/"Resources/Info.plist"
    data = plistlib.loads(plist.read_bytes())
    mac_version, mac_build = data["CFBundleShortVersionString"], data["CFBundleVersion"]
    if (tuple(map(int,mac_version.split("."))),int(mac_build)) > (tuple(map(int,version.split("."))),int(build)):
        version, build = mac_version, mac_build
    data.update(CFBundleShortVersionString=version,CFBundleVersion=build)
    plist.write_bytes(plistlib.dumps(data,sort_keys=False))
    env = dict(os.environ,JARVIS_CLOUD="NO")
    env.setdefault("SIGNING_IDENTITY","Apple Development")
    sp.run(["bash","scripts/build.sh","release"],cwd=stage,env=env,check=True)
    incoming = stage/"dist/Mac.noindex"/app.name
    sp.run(["codesign","--verify","--deep","--strict",incoming],check=True)
    if app.exists():
        before = plistlib.loads((app/"Contents/Info.plist").read_bytes())
        if app.is_symlink() or before["CFBundleIdentifier"] != data["CFBundleIdentifier"] or int(before["CFBundleVersion"]) > int(build):
            raise SystemExit("Existing preview has an unexpected identity or newer version")
        app.rename(stage/"previous.app")
    try:
        incoming.rename(app)
    except Exception:
        if (stage/"previous.app").exists():
            (stage/"previous.app").rename(app)
        raise
shutil.copy2("scripts/Jarvis-Mobile-Install.command",out.parent)
shutil.copy2("scripts/Jarvis-Mac-Preview.command",out.parent)
shutil.copy2("scripts/Jarvis-Pair-Check.command",out.parent)
shutil.copy2("scripts/Jarvis-Watch-Update.command",out.parent)
print("Mac preview ready",version,build,app)
