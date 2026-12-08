#!/usr/bin/env bash
# Bring the whole multi-cloud lab up:
#   1) terragrunt apply (aws-network + gcp-network -> eks, gke, vpn)
#   2) kubeconfig contexts "eks" and "gke"
#   3) shared Istio CA -> "cacerts" secret + the same network label in both clusters
#   4) Argo CD in EKS, both clusters registered (labels drive the ApplicationSets)
#   5) root app -> Argo CD installs Istio (single-network ambient) and monitoring
#   6) Istio remote secrets (each istiod watches the other cluster's API server)
#   7) Route 53 failover records (terraform/dns) + EKS URL for the dr-watcher
#
# Usage: scripts/bootstrap.sh [--skip-terraform]
# Needs: aws, gcloud (+ gke-gcloud-auth-plugin), kubectl, helm, istioctl, terragrunt, openssl
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TF_ROOT="$ROOT/terraform/root.hcl"

# read settings from terraform/root.hcl so there's one place to change them
hcl() { grep -E "^\s*$1\s*=" "$TF_ROOT" | head -1 | sed -E 's/.*=\s*"([^"]*)".*/\1/'; }
AWS_REGION="$(hcl aws_region)"
EKS_NAME="$(hcl eks_cluster_name)"
GCP_PROJECT="$(hcl gcp_project_id)"
GCP_ZONE="$(hcl gcp_zone)"
GKE_NAME="$(hcl gke_cluster_name)"
ARGOCD_CHART_VERSION="${ARGOCD_CHART_VERSION:-^10.0.0}"

# Single-network mesh: both clusters share one network name (pod IPs routable over the VPN)
MESH_NETWORK="shared"

[[ "$GCP_PROJECT" == "CHANGE_ME" ]] && { echo "Set gcp_project_id in terraform/root.hcl first"; exit 1; }
[[ -z "${API_WEATHER:-}" ]] && { echo "export API_WEATHER=<WeatherAPI key> first"; exit 1; }

for bin in aws gcloud gke-gcloud-auth-plugin kubectl helm istioctl terragrunt openssl; do
  command -v "$bin" >/dev/null || { echo "missing: $bin"; exit 1; }
done

echo "==> 1/7  terraform"
if [[ "${1:-}" != "--skip-terraform" ]]; then
  terragrunt run --all --non-interactive --working-dir "$ROOT/terraform" apply
fi

echo "==> 2/7  kubeconfig contexts: eks, gke"
aws eks update-kubeconfig --region "$AWS_REGION" --name "$EKS_NAME" --alias eks >/dev/null
gcloud container clusters get-credentials "$GKE_NAME" --zone "$GCP_ZONE" --project "$GCP_PROJECT" >/dev/null
kubectl config delete-context gke >/dev/null 2>&1 || true
kubectl config rename-context "gke_${GCP_PROJECT}_${GCP_ZONE}_${GKE_NAME}" gke >/dev/null

echo "==> 3/7  shared Istio CA + network label"
"$ROOT/scripts/make-certs.sh"
for c in eks gke; do
  kubectl --context "$c" create namespace istio-system --dry-run=client -o yaml | kubectl --context "$c" apply -f - >/dev/null
  kubectl --context "$c" label namespace istio-system "topology.istio.io/network=$MESH_NETWORK" --overwrite >/dev/null
  # istiod only picks up cacerts at start, so this must exist before Argo CD installs istiod
  kubectl --context "$c" -n istio-system create secret generic cacerts \
    --from-file="$ROOT/istio/certs/$c/ca-cert.pem" \
    --from-file="$ROOT/istio/certs/$c/ca-key.pem" \
    --from-file="$ROOT/istio/certs/$c/root-cert.pem" \
    --from-file="$ROOT/istio/certs/$c/cert-chain.pem" \
    --dry-run=client -o yaml | kubectl --context "$c" apply -f - >/dev/null
done

# Grafana admin (GKE), never in git
kubectl --context gke create namespace monitoring --dry-run=client -o yaml | kubectl --context gke apply -f - >/dev/null
kubectl --context gke label namespace monitoring istio.io/dataplane-mode=ambient --overwrite >/dev/null
if ! kubectl --context gke -n monitoring get secret grafana-admin >/dev/null 2>&1; then
  kubectl --context gke -n monitoring create secret generic grafana-admin \
    --from-literal=admin-user=admin --from-literal=admin-password="$(openssl rand -base64 18)" >/dev/null
fi

# WeatherAPI key for the weather app (EKS primary + GKE pilot light), never in git
for c in eks gke; do
  kubectl --context "$c" create namespace weather --dry-run=client -o yaml | kubectl --context "$c" apply -f - >/dev/null
  kubectl --context "$c" label namespace weather istio.io/dataplane-mode=ambient --overwrite >/dev/null
  kubectl --context "$c" -n weather create secret generic weather-api --from-literal=API_WEATHER="$API_WEATHER" \
    --dry-run=client -o yaml | kubectl --context "$c" apply -f - >/dev/null
done

echo "==> 4/7  Argo CD in EKS + cluster registration"
helm repo add argo https://argoproj.github.io/argo-helm >/dev/null 2>&1 || true
helm repo update argo >/dev/null
helm upgrade --install argocd argo/argo-cd --kube-context eks -n argocd --create-namespace \
  --version "$ARGOCD_CHART_VERSION" --wait >/dev/null

# EKS = Argo CD's own cluster. A secret for it only to give it a name + labels.
kubectl --context eks apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: cluster-eks
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: cluster
    mesh: "true"
    network: $MESH_NETWORK
stringData:
  name: eks
  server: https://kubernetes.default.svc
  config: '{"tlsClientConfig":{"insecure":false}}'
EOF

# GKE: a ServiceAccount token Argo CD uses to reach GKE's API (allowed from EKS's NAT IP)
kubectl --context gke apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: ServiceAccount
metadata:
  name: argocd-manager
  namespace: kube-system
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: argocd-manager
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cluster-admin
subjects:
  - kind: ServiceAccount
    name: argocd-manager
    namespace: kube-system
---
apiVersion: v1
kind: Secret
metadata:
  name: argocd-manager-token
  namespace: kube-system
  annotations:
    kubernetes.io/service-account.name: argocd-manager
type: kubernetes.io/service-account-token
EOF
for _ in $(seq 1 30); do
  TOKEN="$(kubectl --context gke -n kube-system get secret argocd-manager-token -o jsonpath='{.data.token}' 2>/dev/null | base64 -d || true)"
  [[ -n "$TOKEN" ]] && break
  sleep 2
done
CA_DATA="$(kubectl --context gke -n kube-system get secret argocd-manager-token -o jsonpath='{.data.ca\.crt}')"
GKE_SERVER="https://$(gcloud container clusters describe "$GKE_NAME" --zone "$GCP_ZONE" --project "$GCP_PROJECT" --format='value(endpoint)')"

kubectl --context eks apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: cluster-gke
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: cluster
    mesh: "true"
    network: $MESH_NETWORK
stringData:
  name: gke
  server: $GKE_SERVER
  config: '{"bearerToken":"$TOKEN","tlsClientConfig":{"insecure":false,"caData":"$CA_DATA"}}'
EOF

# Private repo? export GIT_USERNAME + GIT_TOKEN before running
if [[ -n "${GIT_TOKEN:-}" ]]; then
  REPO_URL="$(grep -m1 repoURL "$ROOT/gitops/root-app.yaml" | awk '{print $2}')"
  kubectl --context eks -n argocd create secret generic repo-multiclaster \
    --from-literal=type=git --from-literal=url="$REPO_URL" \
    --from-literal=username="${GIT_USERNAME:-git}" --from-literal=password="$GIT_TOKEN" \
    --dry-run=client -o yaml | kubectl --context eks label --local -f - argocd.argoproj.io/secret-type=repository -o yaml \
    | kubectl --context eks apply -f - >/dev/null
fi

echo "==> 5/7  root app (Argo CD takes over)"
kubectl --context eks apply -f "$ROOT/gitops/root-app.yaml" >/dev/null

echo "    waiting for istiod in both clusters (first sync takes a few minutes)..."
for c in eks gke; do
  for _ in $(seq 1 90); do
    kubectl --context "$c" -n istio-system get deploy istiod >/dev/null 2>&1 && break
    sleep 10
  done
  kubectl --context "$c" -n istio-system rollout status deploy/istiod --timeout=5m
done

echo "==> 6/7  Istio remote secrets (cross-cluster endpoint discovery)"
istioctl create-remote-secret --context=eks --name=eks | kubectl --context gke apply -f - >/dev/null
istioctl create-remote-secret --context=gke --name=gke | kubectl --context eks apply -f - >/dev/null

echo "==> 7/7  DR: Route 53 failover records + the EKS URL for the dr-watcher in GKE"
lb_addr() { # $1 context, $2 jsonpath field (hostname | ip)
  for _ in $(seq 1 60); do
    addr="$(kubectl --context "$1" -n ingress get svc ingress-istio -o jsonpath="{.status.loadBalancer.ingress[0].$2}" 2>/dev/null || true)"
    [[ -n "$addr" ]] && { echo "$addr"; return; }
    sleep 10
  done
  echo "timed out waiting for the $1 ingress LB" >&2; exit 1
}
EKS_LB="$(lb_addr eks hostname)"
GKE_LB="$(lb_addr gke ip)"
echo "    eks: $EKS_LB   gke: $GKE_LB"
kubectl --context gke create namespace dr --dry-run=client -o yaml | kubectl --context gke apply -f - >/dev/null
kubectl --context gke -n dr create configmap dr-target --from-literal=EKS_URL="http://$EKS_LB" \
  --dry-run=client -o yaml | kubectl --context gke apply -f - >/dev/null
TF_VAR_eks_lb_hostname="$EKS_LB" TF_VAR_gke_lb_ip="$GKE_LB" \
  terragrunt run --non-interactive --working-dir "$ROOT/terraform/dns" -- apply -auto-approve

cat <<EOF

Done.

  Argo CD:  kubectl --context eks -n argocd port-forward svc/argocd-server 8080:443
            password: kubectl --context eks -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
  Grafana:  kubectl --context gke -n monitoring port-forward svc/grafana 3000:80
            password: kubectl --context gke -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d
  Weather:  http://weather-mc.tomerbahar.click   (DNS can take a few minutes the first time)
            direct: http://$EKS_LB  |  http://$GKE_LB (503 until a failover: pilot light)
  DR:       kubectl --context gke -n dr logs deploy/dr-watcher -f
  Chaos:    kubectl --context eks -n chaos-mesh port-forward svc/chaos-dashboard 2333:2333   (experiments: chaos/README.md)
EOF
