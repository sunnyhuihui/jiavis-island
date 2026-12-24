#!/bin/bash
# Run via sudo in the private edge directory. No OS-wide trust changes.
set -euo pipefail
umask 077
test "$EUID" -eq 0
python3 -c 'import ipaddress,sys; a=ipaddress.IPv4Address(sys.argv[1]); assert a.is_global and not a.is_multicast' "$1"
test ! -e identity
temp="$(mktemp -d /run/island-cert.XXXXXXXX)"
trap 'rm -f "$temp"/{issuer.key,ca.pem,leaf.csr,leaf.key,chain.pem,ext}; rmdir "$temp"' EXIT
(
 cd "$temp"
 openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 366 -sha256 \
  -subj "/CN=Jarvis Island private anchor" -keyout issuer.key -out ca.pem \
  -addext "basicConstraints=critical,CA:TRUE,pathlen:0" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
 openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout leaf.key \
  -subj "/CN=Jarvis Island" -out leaf.csr 2>/dev/null
 printf '%s\n' 'basicConstraints=critical,CA:FALSE' 'keyUsage=critical,digitalSignature' 'extendedKeyUsage=serverAuth' "subjectAltName=IP:$1" > ext
 openssl x509 -req -in leaf.csr -CA ca.pem -CAkey issuer.key -set_serial "0x$(openssl rand -hex 16)" -days 365 -sha256 -extfile ext -out chain.pem 2>/dev/null
 openssl verify -CAfile ca.pem -verify_ip "$1" -purpose sslserver chain.pem
 cat ca.pem >> chain.pem
)
install -d -m 0700 -o root -g root identity
install -m 0600 -o root -g root "$temp/leaf.key" "$temp/chain.pem" "$temp/ca.pem" identity/
