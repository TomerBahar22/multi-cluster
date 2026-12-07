#!/usr/bin/env bash
# Tear the lab down. Any LoadBalancer Service made by Kubernetes is not in Terraform state and
# would block VPC/subnet deletion, so remove them first. (The single-network mesh creates none,
# but anything added later — e.g. the weather app's ingress — would.)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

echo "==> 1/3  stop Argo CD from re-creating things"
kubectl --context eks -n argocd scale statefulset argocd-application-controller --replicas=0 >/dev/null 2>&1 || true

echo "==> 2/3  delete LoadBalancer Services (cloud LBs Terraform doesn't know about)"
for c in eks gke; do
  kubectl --context "$c" get svc -A -o jsonpath='{range .items[?(@.spec.type=="LoadBalancer")]}{.metadata.namespace}{" "}{.metadata.name}{"\n"}{end}' 2>/dev/null \
    | while read -r ns name; do
        [[ -n "$name" ]] && kubectl --context "$c" -n "$ns" delete svc "$name" --ignore-not-found >/dev/null 2>&1 || true
      done
done
for c in eks gke; do
  for _ in $(seq 1 30); do
    n="$(kubectl --context "$c" get svc -A -o jsonpath='{range .items[?(@.spec.type=="LoadBalancer")]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -c . || true)"
    [[ "$n" == "0" ]] && break
    sleep 10
  done
  echo "    $c: LoadBalancer services left: ${n:-unknown}"
done
sleep 30 # let the cloud LBs finish deleting

echo "==> 3/3  terragrunt destroy (vpn, eks, gke -> networks)"
if ! terragrunt run --all --non-interactive --working-dir "$ROOT/terraform" destroy; then
  echo "ERROR: destroy failed — check both consoles for leftover (billable) resources."
  exit 1
fi

kubectl config delete-context eks >/dev/null 2>&1 || true
kubectl config delete-context gke >/dev/null 2>&1 || true
echo "Done. (istio/certs is kept on purpose: same CA every day.)"
