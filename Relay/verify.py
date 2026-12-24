#!/usr/bin/env python3
"""Exercise a disposable, synthetic link. Do not print identifiers, keys or payloads."""
import argparse
import base64
import http.client
import ipaddress
import json
import os
import re
import socket
import ssl
import subprocess
import time
import uuid
from contextlib import contextmanager

def host():
    alias = os.environ.get("JARVIS_RELAY_SSH", "")
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,120}", alias):
        raise SystemExit("Set JARVIS_RELAY_SSH to an authorized SSH host alias.")
    return alias


def root():
    path = os.environ.get("JARVIS_RELAY_ROOT", "/opt/island")
    if not re.fullmatch(r"(?:/[A-Za-z0-9_-][A-Za-z0-9_.-]*)+", path):
        raise SystemExit("Expected an absolute relay root without shell metacharacters.")
    return path


SSH = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8"]


def remote(command, data=b""):
    return subprocess.run(SSH + [host(), command], input=data, stdout=subprocess.PIPE, check=True, timeout=20).stdout


def public_ip():
    config = subprocess.check_output(["ssh", "-G", host()], stderr=subprocess.DEVNULL, text=True)
    return str(ipaddress.IPv4Address(next(row.split()[1] for row in config.splitlines() if row.startswith("hostname "))))


def identity(connect=False):
    path = "/etc/jarvis-reach-relay/anchor.pem" if connect else root() + "/edge/identity/ca.pem"
    return remote("sudo -n cat " + path).decode("ascii")


def admin(action, profile=b""):
    assert action in ("enroll", "revoke")
    return remote("cd " + root() + "/current && sudo -n docker compose exec -T jarvis-island-http /relay " + action, profile)


@contextmanager
def tunnel(port):
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        local = s.getsockname()[1]
    with subprocess.Popen(SSH + ["-o", "ExitOnForwardFailure=yes", "-N", "-L",
                                     f"127.0.0.1:{local}:127.0.0.1:{port}", host()]) as proc:
        try:
            for _ in range(100):
                if proc.poll() is not None:
                    raise RuntimeError("SSH forwarding failed")
                try:
                    with socket.create_connection(("127.0.0.1", local), timeout=0.2):
                        break
                except OSError:
                    time.sleep(0.05)
            yield ("127.0.0.1", local)
        finally:
            proc.terminate()


def run(address, *, check_connect=False):
    ip = public_ip()
    def tls(connect):
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_3
        ctx.load_verify_locations(cadata=identity(connect))
        if not connect:
            ctx.set_alpn_protocols(["http/1.1"])
        return ctx
    if check_connect:
        with tls(True).wrap_socket(socket.create_connection(address, timeout=8), server_hostname=ip) as conn:
            assert conn.version() == "TLSv1.3" and conn.selected_alpn_protocol() is None
            print("PASS Connect original TLS identity (non-HTTP)")
    ctx = tls(False)
    def request(method, path, token, payload=None, status=200, tag=None):
        c = http.client.HTTPSConnection(ip, 443, timeout=8, context=ctx)
        c._create_connection = lambda *args, **kwargs: socket.create_connection(address, timeout=8)
        headers = {"Content-Type":"application/json"}
        if token:
            headers["Authorization"] = "Bearer " + token
        if tag:
            headers["If-None-Match"] = tag
        c.request(method, path, body=json.dumps(payload) if payload is not None else None, headers=headers)
        r = c.getresponse()
        raw = r.read()
        c.close()
        if r.status != status:
            raise RuntimeError(f"{method} {path} HTTP {r.status}, expected {status}")
        if status == 200:
            return json.loads(raw), r.getheader("etag")
    def post(path, token, data=None, status=200):
        out = request("POST", "/apps/jarvis-island/v1/" + path, token, data or {}, status)
        return out[0] if out else None
    snapshot = "/apps/jarvis-island/v1/snapshot"
    request("GET", "/healthz", None, status=404)
    request("GET", "/apps/jarvis-island/healthz", None, status=404)
    request("GET", snapshot, None, status=401)
    print("PASS Island TLS, path isolation, unauthenticated access denied")
    opaque = lambda: base64.b64encode(os.urandom(96)).decode()
    profile = admin("enroll")
    try:
        mac = json.loads(profile)["credential"]
        invite = post("invite",mac)["credential"]
        phone = post("claim",invite)["credential"]
        post("claim",invite,status=401)
        post("sync",phone,status=401)
        request("GET",snapshot,mac,status=401)
        frame = opaque()
        assert post("sync",mac,{"frame":frame})["paired"]
        state,tag = request("GET", snapshot, phone)
        assert state["frame"]==frame and tag
        request("GET",snapshot,phone,status=304,tag=tag)
        print("PASS one-use pairing, role separation, snapshot, conditional fetch")
        action = {"id": str(uuid.uuid4()), "box":opaque()}
        receipt = {"id": action["id"], "box":opaque()}
        post("action",phone,{"updates":[action]})
        post("action",phone,{"updates":[action]})
        assert post("sync",mac)["updates"]==[action]
        assert post("sync",mac,{"updates":[receipt]})["updates"]==[]
        assert request("GET",snapshot,phone)[0]["updates"]==[receipt]
        assert post("sync",mac)["updates"]==[]
        request("DELETE","/apps/jarvis-island/v1/link",mac)
        request("GET",snapshot,phone,status=401)
        print("PASS action retry, single delivery record, encrypted receipt round trip, revoke")
    finally:
        admin("revoke",profile)
        print("PASS fixture removed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--staging", action="store_true")
    parser.add_argument("--connect", action="store_true", help="Also check an explicitly co-hosted Connect service.")
    args = parser.parse_args()
    if not __debug__:
        raise SystemExit("Run without -O so checks remain enabled.")
    if args.staging:
        with tunnel(19443) as dest:
            run(dest, check_connect=args.connect)
    else:
        run((public_ip(),443), check_connect=args.connect)
