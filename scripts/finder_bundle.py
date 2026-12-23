"""Embed the Finder Sync extension only when the host can share a signed App Group."""
from pathlib import Path
import plistlib
import re
import subprocess as sp
import sys

SHARED = ["-D","FINDER_EXTENSION",*sorted(Path("Sources/IslandCore").glob("Finder*.swift")),
          "Sources/JiavisIsland/FinderNewMenu.swift"]


def embed(app, group, identity, timestamp):
    info = plistlib.loads((app/"Contents/Info.plist").read_bytes())
    extension = app/"Contents/PlugIns/JarvisFinder.appex"
    binary = extension/"Contents/MacOS/JarvisFinder"
    binary.parent.mkdir(parents=True)
    metadata = dict(CFBundleIdentifier=info["CFBundleIdentifier"]+".menus", CFBundleName="Jarvis 新建文件",
                    CFBundleExecutable=binary.name, CFBundlePackageType="XPC!", CFBundleVersion=info["CFBundleVersion"],
                    CFBundleShortVersionString=info["CFBundleShortVersionString"], LSMinimumSystemVersion="13.0",
                    JarvisFinderGroup=group, NSExtension=dict(NSExtensionPointIdentifier="com.apple.FinderSync",
                                                            NSExtensionPrincipalClass="IslandFinder"))
    (extension/"Contents/Info.plist").write_bytes(plistlib.dumps(metadata))
    host = app/"Contents/MacOS"/info["CFBundleExecutable"]
    archs = sp.check_output(["lipo","-archs",host],text=True).split()
    slices = []
    for arch in archs:
        output = app.parent/("JarvisFinder-"+arch)
        sp.run(["swiftc","-parse-as-library","-application-extension","-O","-target",arch+"-apple-macosx13.0",
                "-Xlinker","-e","-Xlinker","_NSExtensionMain","-framework","FinderSync",*SHARED,
                "Finder/Extension/IslandFinder.swift","-o",output],check=True)
        slices.append(output)
    sp.run(["lipo","-create",*slices,"-output",binary],check=True)
    entitlements = app.parent/"FinderExtension.entitlements"
    entitlements.write_bytes(plistlib.dumps({"com.apple.security.app-sandbox":True,
                                           "com.apple.security.application-groups":[group]}))
    sp.run(["codesign","--force","--sign",identity,"--options","runtime",timestamp,
            "--entitlements",entitlements,extension],check=True)


def prepare(app, identity, timestamp):
    info_file = app/"Contents/Info.plist"
    info = plistlib.loads(info_file.read_bytes())
    entitlements = app.parent/"Host.entitlements"
    values = plistlib.loads(entitlements.read_bytes()) if entitlements.exists() else {}
    values["com.apple.security.automation.apple-events"] = True
    if identity != "-":
        report = sp.check_output(["codesign","-dv",app/"Contents/Helpers/jiavis"],stderr=sp.STDOUT)
        team = re.search(rb"TeamIdentifier=([A-Z0-9]{10})\b",report)
        if not team:
            raise SystemExit("Finder Sync requires a team signing identity")
        group = team[1].decode()+"."+info["CFBundleIdentifier"]+".finder"
        values["com.apple.security.application-groups"] = [group]
        info["JarvisFinderGroup"] = group
        info_file.write_bytes(plistlib.dumps(info))
        embed(app,group,identity,timestamp)
    entitlements.write_bytes(plistlib.dumps(values))


if __name__ == "__main__":
    prepare(Path(sys.argv[1]),sys.argv[2],sys.argv[3])
