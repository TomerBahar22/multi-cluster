# Multi-Cloud Kubernetes: EKS + GKE

A weather app on two clouds: Amazon EKS serves the traffic, and Google GKE is a low-cost standby for disaster recovery. The clusters are joined by a site-to-site VPN and one Istio mesh, and both are deployed from a single Argo CD.

## Architecture

```mermaid
flowchart LR
    user[User] --> dns["Route 53<br/>failover records"]
    dns -- primary --> eksgw
    dns -. secondary .-> gkegw
    subgraph aws["AWS eu-north-1"]
        eksgw[Istio ingress] --> eksapp["weather x2"]
        argo[Argo CD]
        alloyeks[Alloy]
    end
    subgraph gcp["GCP europe-north1"]
        gkegw[Istio ingress] --> gkeapp["weather x0<br/>(pilot light)"]
        watcher[dr-watcher] -- scales --> gkeapp
        mon["Prometheus, Loki,<br/>Tempo, Grafana"]
    end
    argo -- deploys --> gcp
    alloyeks -- "VPN + mTLS" --> mon
    watcher -. "health check" .-> eksgw
```

## Stack and design decisions

Terraform, Terragrunt, EKS, GKE, Istio ambient, Argo CD, Kustomize, Prometheus, Loki, Tempo, Grafana, Alloy, Chaos Mesh, Route 53.

| Decision | Why |
|---|---|
| Site-to-site VPN with 2 IPsec tunnels and BGP | Pods reach each other on private IPs, and new ranges are advertised automatically |
| One Istio ambient mesh, single network, STRICT mTLS | The network is already flat, so no extra gateways or sidecars are needed |
| Shared root CA with one intermediate per cluster | Pods in both clouds trust each other, and a leaked intermediate affects only one cluster |
| One Argo CD with ApplicationSets | One template creates one app per cluster |
| Monitoring in GKE, collectors in both clusters | EKS telemetry crosses the clouds through the mesh |
| Pilot light: 0 app replicas in GKE | No idle app pods. The app is stateless, so there is no data to replicate |
| Watcher allowed to scale one Deployment only | Least privilege, and it runs on the side that has to survive |

The alternatives and trade-offs for each choice are in [docs/decisions.md](docs/decisions.md).

## Layout

```
terraform/   Terragrunt units: aws-network, gcp-network, eks, gke, vpn, dns
gitops/      Argo CD apps, Helm values and manifests
chaos/       Chaos Mesh experiments and DR drills, applied by hand
scripts/     bootstrap.sh, teardown.sh, make-certs.sh
docs/        architecture decisions
```

## Run

You need AWS and GCP accounts, a Route 53 zone, a [WeatherAPI](https://www.weatherapi.com/) key, and `terraform`, `terragrunt`, `aws`, `gcloud` with `gke-gcloud-auth-plugin`, `kubectl`, `helm`, `istioctl` and `openssl`.

Before the first run, change these to your own:

- `gcp_project_id` and the S3 state `bucket` in `terraform/root.hcl`
- `admin_principal_arn` in `terraform/eks/main.tf`
- `hosted_zone` in `terraform/dns/main.tf`
- the repo URLs in `gitops/`, if you use a fork

```bash
gcloud auth application-default login
export API_WEATHER=<WeatherAPI key>
scripts/bootstrap.sh
```

## Tear down

```bash
scripts/teardown.sh
```

It deletes the cloud load balancers first, because Terraform doesn't manage them and they would block the VPC deletion.

## Status

**Built:** both networks and clusters, the VPN, the mesh, GitOps, monitoring, the DR watcher, the DNS failover records and seven chaos experiments.

**Not verified yet:** the failover drills and chaos experiments have no recorded results. The recovery times in `docs/decisions.md` are estimates.

**Planned:** run the drills, record the measured recovery time, and add HTTPS (the app is HTTP only).
