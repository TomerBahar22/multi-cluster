# multi-cluster

Weather app on two clouds: EKS (AWS) + GKE (GCP), joined by a site-to-site VPN, one Istio ambient
mesh across both, monitoring (Prometheus, Loki, Tempo, Grafana) in GKE.

Why each piece was chosen and the alternatives: [docs/decisions.md](docs/decisions.md)

```
AWS eu-north-1  10.0.0.0/16                         GCP europe-north1  10.20.0.0/20
  EKS: Argo CD, istiod, ztunnel, Alloy  ══ VPN ══   GKE: istiod, ztunnel, Alloy,
                                       (BGP)              Prometheus, Loki, Tempo, Grafana
```

## Layout

```
terraform/   Terragrunt units: aws-network, gcp-network -> eks, gke, vpn
gitops/      Argo CD apps (one app per cluster via ApplicationSets), values, manifests
scripts/     bootstrap.sh, teardown.sh, make-certs.sh
docs/        decisions.md
```

## Setup (once)

1. Set `gcp_project_id` in `terraform/root.hcl` and log in to GCP:
   ```bash
   gcloud auth application-default login
   ```
2. Tools: `terraform`, `terragrunt`, `aws`, `gcloud` + `gke-gcloud-auth-plugin`, `kubectl`, `helm`, `istioctl` 1.32.1.

## Run

```bash
scripts/bootstrap.sh     # infra + Argo CD + mesh (prints Argo CD / Grafana access)
scripts/teardown.sh      # end of day
```

## Test

```bash
kubectl --context eks -n sample exec deploy/curl -- curl -s helloworld:5000/hello   # EKS -> GKE through the mesh
```
Grafana → Explore: `sum by (source_cluster, destination_cluster) (rate(istio_tcp_sent_bytes_total[5m]))`
