"""Keep the Mac, phone and watches on one version. Export only reviewed Git content."""
import argparse
import os
from pathlib import Path
import plistlib
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def check_versions():
    mac = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
    version, build = mac["CFBundleShortVersionString"], mac["CFBundleVersion"]
    if not re.fullmatch(r"\d+\.\d+\.\d+", version) or not re.fullmatch(r"\d+", build):
        raise SystemExit("Expected numeric release and build versions")
    for name in ("Mobile/JarvisMobile.xcodeproj", "Watch/JarvisWatch.xcodeproj"):
        project = (ROOT / name / "project.pbxproj").read_text()
        for key, expected in (("MARKETING_VERSION", version), ("CURRENT_PROJECT_VERSION", build)):
            values = re.findall(r"\b" + key + r'\s*=\s*"?([^";\s]+)"?\s*;', project)
            if len(values) < 2 or set(values) != {expected}:
                raise SystemExit(f"{name}: expected {key} = {expected} for every configuration")
    tag = os.getenv("GITHUB_REF", "")
    if tag.startswith("refs/tags/v") and tag != "refs/tags/v" + version:
        raise SystemExit(f"Release tag must be v{version}")
    print(f"Mac, iPhone and Watch versions match: {version} ({build})")
    return version


def export(version, destination):
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=ROOT)

    if git("rev-parse", "--show-prefix").strip() or git("status", "--porcelain", "-z", "--untracked-files=all"):
        raise SystemExit("Package a clean checkout with all release changes committed.")
    commit = git("rev-parse", "HEAD").decode().strip()
    entries = git("ls-tree", "-r", "-z", commit).split(b"\0")
    files = set()
    roots = set(".github .gitignore LICENSE Makefile Package.swift README.md Finder Mobile Relay Resources Sources Tests Watch docs integrations scripts".split())
    private = re.compile(r"(^|/)(?:\.env(?:\..*)?|identity|secrets|xcuserdata|DerivedData|Relay\.json|profile\.json|pair\.txt)(/|$)|\.(?:p8|p12|pem|cer|crt|der|pfx|key|keystore|jks|mobileprovision|provisionprofile|xcuserstate|ipa|log|dmg)$", re.I)
    for entry in filter(None, entries):
        info, path = entry.decode().split("\t", 1)
        if not info.startswith(("100644 blob ", "100755 blob ")) or path.split("/")[0] not in roots or private.search(path):
            raise SystemExit(f"Review unexpected release file: {path}")
        files.add(path)
    if not {"Mobile/Phone/JarvisMobile.swift", "Mobile/Watch/Companion.swift", "Relay/main.go", "Finder/Extension/IslandFinder.swift"} <= files:
        raise SystemExit("Missing a component of the complete source release")
    git("archive", "--format=zip", f"--prefix=jiavis-island-{version}/", "-o", str(destination.resolve()), commit)
    print(f"Archived {len(files)} tracked source files")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--zip", type=Path)
    args = parser.parse_args()
    version = check_versions()
    if args.zip:
        export(version, args.zip)
