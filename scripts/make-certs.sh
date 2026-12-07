#!/usr/bin/env bash
# One shared root CA + one intermediate CA per cluster (what Istio's tools/certs Makefile makes).
# Both istiods sign workload certs with their intermediate; both trust the same root,
# so a pod in EKS and a pod in GKE accept each other's mTLS certs.
#
# Run once. Keep istio/certs/ out of git (.gitignore) — root-key.pem is the key to the whole mesh.
set -euo pipefail

CERTS_DIR="$(cd "$(dirname "$0")/.." && pwd)/istio/certs"
CLUSTERS=(eks gke)
mkdir -p "$CERTS_DIR"
cd "$CERTS_DIR"

if [[ -f root-cert.pem ]]; then
  echo "root CA already exists in $CERTS_DIR, skipping root"
else
  openssl genrsa -out root-key.pem 4096
  cat > root.conf <<'EOF'
[req]
distinguished_name = dn
prompt = no
x509_extensions = v3
[dn]
O = Istio
CN = Multicluster Root CA
[v3]
basicConstraints = critical, CA:true
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
EOF
  openssl req -x509 -new -key root-key.pem -sha256 -days 3650 -config root.conf -out root-cert.pem
  echo "root CA created"
fi

for c in "${CLUSTERS[@]}"; do
  if [[ -f "$c/ca-cert.pem" ]]; then
    echo "$c intermediate exists, skipping"
    continue
  fi
  mkdir -p "$c"
  openssl genrsa -out "$c/ca-key.pem" 4096
  cat > "$c/ca.conf" <<EOF
[req]
distinguished_name = dn
prompt = no
req_extensions = v3
[dn]
O = Istio
CN = Intermediate CA
L = $c
[v3]
basicConstraints = critical, CA:true, pathlen:0
keyUsage = critical, digitalSignature, nonRepudiation, keyEncipherment, keyCertSign
subjectAltName = DNS:istiod.istio-system.svc
subjectKeyIdentifier = hash
EOF
  openssl req -new -key "$c/ca-key.pem" -config "$c/ca.conf" -out "$c/ca.csr"
  openssl x509 -req -in "$c/ca.csr" -CA root-cert.pem -CAkey root-key.pem -CAcreateserial \
    -days 730 -sha256 -extfile "$c/ca.conf" -extensions v3 -out "$c/ca-cert.pem"
  cp root-cert.pem "$c/root-cert.pem"
  cat "$c/ca-cert.pem" root-cert.pem > "$c/cert-chain.pem"
  rm -f "$c/ca.csr"
  echo "$c intermediate created"
done
