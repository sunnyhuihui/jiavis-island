#!/bin/bash
# Private co-hosting only. Must not interrupt active Connect users.
set -euo pipefail
test "$EUID" = 0
cd "${JARVIS_RELAY_ROOT:-/opt/island}/edge"
exec 9>/run/lock/jarvis-island-ingress.lock
flock -n 9
override=/etc/systemd/system/jarvis-reach-relay.service.d/90-island-edge.conf
binding=/etc/jarvis-reach-relay/island-loopback.env
service=jarvis-reach-relay.service
nic="$(awk -F= '/^REACH_BIND=/{print $2}' /etc/jarvis-reach-relay/relay.env)"
test "$nic" != 127.0.0.1 && test -n "$nic"
ip -4 -o addr | awk '{split($4,a,"/");print a[1]}' |grep -Fxq "$nic"
grep -qx REACH_PORT=443 /etc/jarvis-reach-relay/relay.env
systemctl is-active --quiet "$service"
idle(){
    test "$(ss -Htn state established '( sport = :443 )' |wc -l)" -eq 0 || { echo "Busy, keeping current routing"; return 1; }
}
verify(){
    python3 - "$nic" <<'PY'
import socket,ssl,sys
addr=sys.argv[1]
public=open("/etc/jarvis-reach-relay/address").read().strip()
for remote in (True,False):
    ca="/etc/jarvis-reach-relay/anchor.pem" if remote else "identity/ca.pem"
    c=ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    c.minimum_version=ssl.TLSVersion.TLSv1_3
    c.load_verify_locations(cafile=ca)
    if not remote:c.set_alpn_protocols(["http/1.1"])
    with socket.create_connection((addr,443),timeout=4) as sock, c.wrap_socket(sock,server_hostname=public) as s:
        if not remote:
            s.sendall(b"GET /apps/jarvis-island/v1/snapshot HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
            assert s.recv(4096).startswith(b"HTTP/1.1 401")
    print("verified:","Connect TLS passthrough" if remote else "Jarvis Island TLS and auth")
PY
}
rollback(){
    set +e
    docker compose stop -t 4 ingress </dev/null
    if grep -q 'island-loopback.env' "$override";then unlink "$override";fi
    if grep -qx 'REACH_BIND=127.0.0.1' "$binding";then unlink "$binding";fi
    systemctl daemon-reload
    systemctl restart "$service"
    cp conf/preview.backup conf/nginx.conf
    echo "Restored previous direct listener"
}
case "${1:-}" in
    rollback) test -s conf/preview.backup && test -f "$override"; idle; rollback; exit;;
    verify) verify; exit;;
    activate) ;;
    *) exit 64;;
esac
test ! -e "$override"
test ! -e "$binding"
test "$(ss -Htlpn '( sport = :443 )' |wc -l)" = 1
ss -Htlpn '( sport = :443 )' | grep -Fq "$nic:443 "
idle
cp -p conf/nginx.conf conf/preview.backup
sed "s/@LISTEN@/$nic:443/g;s/@CONNECT@/127.0.0.1:443/g" edge.conf.in > conf/next
chmod 644 conf/next
docker compose exec -T ingress nginx -t -c /etc/nginx/next </dev/null
idle
trap 'rollback; exit 1' ERR
install -d -m 0755 /etc/systemd/system/jarvis-reach-relay.service.d
printf 'REACH_BIND=127.0.0.1\n' > "$binding"
chmod 600 "$binding"
printf '[Service]\nEnvironmentFile=%s\n' "$binding" > "$override"
chmod 644 "$override"
systemctl daemon-reload
if ! idle; then
    unlink "$override"; unlink "$binding"; systemctl daemon-reload; exit 2
fi
systemctl restart "$service"
for attempt in {1..40};do
    if ss -Htlpn '( sport = :443 )' |grep -Fq '127.0.0.1:443 ';then break;fi
    sleep .1
done
ss -Htlpn '( sport = :443 )' |grep -Fq '127.0.0.1:443 '
mv conf/next conf/nginx.conf
docker compose exec -T ingress nginx -s reload </dev/null
for attempt in {1..40}; do
    if ss -Htlpn '( sport = :443 )' |grep -Fq "$nic:443 ";then break;fi
    sleep .1
done
verify
trap - ERR
echo "Routing switched. Original Connect environment and launch policy unchanged."
