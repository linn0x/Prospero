#!/bin/sh
# run.sh [keys=160] [one-way-delay-ms=20] [seed=42]
set -eu
umask 077
cd "$(dirname "$0")"
work=$(mktemp -d "${TMPDIR:-/tmp}/quic-test.XXXXXXXX")
trap 'rm -f "$work/key.pem" "$work/key.der" "$work/cert.der" "$work/tls.cnf"; rmdir "$work"' EXIT
cat >"$work/tls.cnf" <<'CFG'
[req]
prompt = no
distinguished_name = name
x509_extensions = server
[name]
CN=localhost
[server]
subjectAltName=DNS:localhost
basicConstraints=critical,CA:FALSE
extendedKeyUsage=serverAuth
CFG
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 \
  -config "$work/tls.cnf" -keyout "$work/key.pem" -outform DER -out "$work/cert.der"
openssl pkcs8 -topk8 -nocrypt -in "$work/key.pem" -outform DER -out "$work/key.der"
cargo run --release --locked --quiet -- "$work/cert.der" "$work/key.der" "${1:-160}" "${2:-20}" "${3:-42}"
