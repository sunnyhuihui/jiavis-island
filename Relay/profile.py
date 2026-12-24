#!/usr/bin/env python3
"""Run only from an authorized Mac. Never put a Mac profile in a bundle or source tree."""
import argparse
import base64
import json
import os
import pathlib
import ssl
import stat

from verify import admin, identity, public_ip


def provision(path):
    if path.is_symlink() or path.exists():
        raise SystemExit("Profile already exists. Nothing changed.")
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    if stat.S_IMODE(path.parent.stat().st_mode) & 0o077:
        raise SystemExit("Use a private (0700) profile directory.")
    endpoint = "https://" + public_ip() + "/apps/jarvis-island"
    cert = base64.b64encode(ssl.PEM_cert_to_DER_cert(identity())).decode("ascii")
    raw = admin("enroll")
    try:
        value = dict(json.loads(raw), endpoint=endpoint, anchor=cert)
        with path.open("x") as out:
            json.dump(value, out)
        print("Created private Mac profile. Pairing remains off.")
    except Exception:
        admin("revoke",raw)
        raise


if __name__=="__main__":
    os.umask(0o077)
    parser=argparse.ArgumentParser()
    parser.add_argument("action",choices=["enroll","revoke"])
    parser.add_argument("profile",type=pathlib.Path)
    args=parser.parse_args()
    if args.action=="enroll":
        provision(args.profile)
    else:
        if args.profile.is_symlink() or not args.profile.is_file():
            raise SystemExit("Missing profile.")
        admin("revoke",args.profile.read_bytes())
        args.profile.unlink()
        print("Revoked and removed the selected profile.")
