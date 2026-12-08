# Architecture decisions

Each decision: what problem it answers, the options looked at, what was picked and why,
and what it costs us. Status: **Accepted** = built, **Open** = not decided yet.

| # | Decision | Chosen | Status |
|---|---|---|---|
| [ADR-001](#adr-001-cross-cloud-network) | Cross-cloud network | Site-to-site IPsec VPN | Accepted |
| [ADR-002](#adr-002-vpn-redundancy-and-routing) | VPN redundancy + routing | 2 tunnels, BGP | Accepted |
| [ADR-003](#adr-003-mesh-topology) | Mesh topology | Istio ambient, single-network | Accepted |
| [ADR-004](#adr-004-mesh-trust) | Mesh trust | Shared root CA, intermediate per cluster | Accepted |
| [ADR-005](#adr-005-control-plane-path-api-server-access) | How istiod/Argo CD reach the other API server | Public endpoints, NAT-IP allow-list | Accepted |
| [ADR-006](#adr-006-gitops-layout) | GitOps | One Argo CD (EKS) for both clusters | Accepted |
| [ADR-007](#adr-007-monitoring-location-and-stack) | Monitoring | Backends in GKE, Prometheus | Accepted |
| [ADR-008](#adr-008-kubernetes-on-gcp) | Kubernetes on GCP | GKE Standard, zonal, Spot | Accepted |
| [ADR-009](#adr-009-infrastructure-as-code) | IaC layout | Terragrunt units; modules for AWS, raw for GCP/VPN | Accepted |
| [ADR-010](#adr-010-weather-app-deployment) | Weather app deployment | Both clusters, app without data stores | Accepted |
| [ADR-011](#adr-011-chaos-engineering) | Chaos engineering | Chaos Mesh on both clusters, experiments by hand | Accepted |
| [ADR-012](#adr-012-disaster-recovery-and-failover) | Disaster recovery / failover | Pilot light in GKE + dr-watcher, Route 53 failover | Accepted |

---

## ADR-001: Cross-cloud network

**Problem.** Pods in EKS and GKE must reach each other.

| Option | How | + | − |
|---|---|---|---|
| **Site-to-site VPN** ✅ | AWS VGW ↔ GCP HA VPN, IPsec | Private IPs end to end; nothing in the mesh needs a public address; encrypted twice (IPsec + mTLS) | Hourly cost for the VPN connection + tunnels; more Terraform |
| Plain internet via NAT | Egress through NAT, ingress through public load balancers; Istio mTLS is the only protection | No VPN cost or setup | Every cross-cloud entry point is public; needs public LBs (and with Istio, the multi-network gateway option — see ADR-003) |
| Dedicated interconnect | AWS Direct Connect ↔ Google Cloud Interconnect via a partner | Highest bandwidth, stable latency | Far too expensive / slow to set up for a lab |

**Why.** The VPN makes the two VPCs behave like one private network, which also unlocks the simplest mesh layout (ADR-003).

## ADR-002: VPN redundancy and routing

| Option | + | − |
|---|---|---|
| **2 tunnels (1 AWS VPN connection → GCP HA VPN interface 0)** ✅ | Half the tunnels to pay for; survives one tunnel down | Not Google's 99.99% SLA layout; GCP marks the gateway "not fully redundant" |
| 4 tunnels (2 AWS connections × 2 GCP interfaces) | Full HA, Google's documented pattern | Double the VPN cost |

| Option | + | − |
|---|---|---|
| **BGP (dynamic)** ✅ | GKE pod/service ranges advertised automatically; traffic moves to the healthy tunnel | Two ASNs + router peers to configure |
| Static routes | Fewer moving parts | Every new range added by hand on both sides; no automatic failover between tunnels |

## ADR-003: Mesh topology

**Problem.** One service mesh across both clusters, so a service in EKS can call a service in GKE
by name, with mTLS and identity. Istio needs to know *how* a ztunnel/sidecar reaches a pod in the
other cluster.

**Context.** Thanks to the VPN (ADR-001) every pod IP is routable both ways: EKS pods get VPC IPs
(AWS VPC CNI) and GKE pods get VPC-native IPs that Cloud Router advertises over BGP. The weather
app already runs Istio **ambient** (ztunnel, no sidecars).

| Option | Path of a cross-cluster call | + | − |
|---|---|---|---|
| **A. Ambient, single-network** ✅ | EKS ztunnel → VPN → GKE pod IP (HBONE :15008, received by the GKE node's ztunnel) | Simplest: no extra gateways or LBs, one hop less; uses the flat network the VPN already gives; same ambient setup as the weather app | **Istio marks ambient multicluster single-network as untested** — we may hit bugs no one else has; needs every pod range routable + 15008 open between all of them; breaks if pod CIDRs overlap |
| B. Ambient, multi-network | EKS ztunnel → VPN → GKE **east-west gateway** (one internal LB IP) → GKE pod | **GA / supported**; the other side needs only one IP:port reachable; works even without flat routing (overlapping CIDRs, or the NAT option of ADR-001) | One more hop; 2 extra gateways + internal LBs to run and pay for; more config (`AMBIENT_ENABLE_MULTI_NETWORK`, different network labels, gateway manifests) |
| C. Sidecar, single-network | Envoy sidecar → VPN → remote pod IP | Supported for years; no gateways | Different from the weather app (sidecars in every pod, more memory, pod restarts on mesh changes) |

**Decision.** A — the network is already flat, so a gateway would only add a hop. The risk is
accepted knowingly: this is a lab, and finding out whether single-network ambient works is
itself a result.

**Fallback.** If cross-cluster calls fail in A, switch to B (the supported path):
1. `values/istiod.yaml`: add `env.AMBIENT_ENABLE_MULTI_NETWORK: "true"` (and `AMBIENT_ENABLE_BAGGAGE`).
2. `bootstrap.sh`: give each cluster its own network (`aws`, `gcp`) on the cluster secret and on `istio-system`.
3. Install the Gateway API CRDs on both clusters (experimental channel), then add an east-west `Gateway` per cluster (`gatewayClassName: istio-east-west`, HBONE listener on
   15008) with internal-LB annotations — AWS: `service.beta.kubernetes.io/aws-load-balancer-type: nlb`
   + `aws-load-balancer-internal: "true"`; GCP: `networking.gke.io/load-balancer-type: "Internal"`.

**Result.** *(fill in after the first run: worked / failed, and why)*

## ADR-004: Mesh trust

**Problem.** Pods in different clusters must accept each other's mTLS certificates.

| Option | + | − |
|---|---|---|
| **Shared root CA, one intermediate per cluster (`cacerts` secret)** ✅ | Standard Istio multicluster setup; a leaked intermediate affects one cluster | Root key lives on the laptop (`istio/certs`, gitignored) |
| Each istiod self-signed | Zero setup | No cross-cluster trust — mTLS between clusters fails |
| cert-manager / istio-csr, or Vault as the CA | Production-grade, keys never on disk, rotation | Another system to run in both clusters; Vault would need to be reachable from both |

## ADR-005: Control-plane path (API server access)

**Problem.** Each istiod watches the other cluster's API server (to learn its pods); Argo CD in EKS
deploys into GKE. That traffic must reach the other cloud's Kubernetes API.

| Option | + | − |
|---|---|---|
| **Public endpoints, allow-listed to the other cloud's NAT IP (+ your IP)** ✅ | Works with no extra DNS/routing setup | Control traffic crosses the internet (TLS, but public endpoints exist) |
| Private endpoints over the VPN | **All** cross-cloud traffic in the tunnel; public endpoints can close (except admin access) | ~8 more resources: Route 53 Resolver inbound endpoint + Cloud DNS forwarding zone (so GKE resolves the EKS endpoint to private IPs), GKE peering route export + Cloud Router custom advertisement of the control-plane range, `--server` overrides; Resolver endpoint adds hourly cost |

**Note.** Data traffic (pod ↔ pod) uses the VPN either way; this decision is only about the
control path. Good next step once the mesh works.

## ADR-006: GitOps layout

| Option | + | − |
|---|---|---|
| **One Argo CD in EKS, GKE registered as a 2nd cluster; ApplicationSets with the cluster generator** ✅ | One UI for both clouds; one template → one app per cluster | If EKS is down, nothing syncs (GKE keeps running what it has) |
| One Argo CD per cluster | Each cluster independent — better for DR | Two installs, two UIs, two bootstraps |
| Argo CD in GKE | Survives an AWS outage | Same single point, just moved |

Source of truth: this repo on GitHub. Weather app image: Docker Hub.

## ADR-007: Monitoring location and stack

| Option | + | − |
|---|---|---|
| **Backends in GKE (Prometheus, Loki, Tempo, Grafana); Alloy in both clusters pushes to them through the mesh** ✅ | EKS → GKE telemetry is real cross-cloud mesh traffic to show | GKE is a single point for monitoring |
| Backends in EKS | Next to Argo CD and the main app | Shows nothing cross-cloud |
| Managed (Grafana Cloud, Google Managed Prometheus, CloudWatch) | Nothing to run | Cost, vendor lock-in, less to learn |

| Metrics store | + | − |
|---|---|---|
| **Prometheus with remote-write receiver** ✅ | The assignment names Prometheus; one pod | Not horizontally scalable |
| Mimir (weather app) | Scales, long-term storage | Heavier; "Prometheus-compatible", not Prometheus |
| Thanos | Global view across Prometheis | More components |

## ADR-008: Kubernetes on GCP

| Option | + | − |
|---|---|---|
| **GKE Standard, zonal, 2 × e2-standard-2 Spot** ✅ | Full control of nodes (istio-cni + ztunnel DaemonSets); one zonal cluster's fee covered by the GKE free tier; Spot is cheap | Spot nodes can be reclaimed; zonal = no control-plane HA |
| GKE Autopilot | No node management | Restrictions on privileged DaemonSets — harder for Istio ambient |
| Self-managed (k3s/kubeadm on GCE) | Cheapest | Everything by hand; not "managed Kubernetes" |

## ADR-009: Infrastructure as code

| Option | + | − |
|---|---|---|
| **Terragrunt units (aws-network, gcp-network, eks, gke, vpn)** ✅ | Same pattern as the weather app; small states; dependency outputs wired automatically | Extra tool; mock outputs for plan |
| One plain Terraform root module | One tool, one state, simpler references | One big plan; a failure anywhere blocks everything |

| Option | + | − |
|---|---|---|
| **Registry modules for AWS VPC + EKS; raw resources for GCP + VPN** ✅ | Modules where they save the most (EKS); raw where the two clouds wire into each other | Mixed style |
| Modules everywhere (`terraform-google-modules/*`, `terraform-aws-modules/vpn-gateway`) | Less code | Two modules' interfaces to learn just to connect a tunnel |

## ADR-010: Weather app deployment

**Image.** `docker.io/tomerbahar2/weather:v1.7.5` (Docker Hub, public, versioned tags only).

| Question | Chosen | Alternative | Why |
|---|---|---|---|
| Where it runs | **EKS 2 replicas; GKE 0 (pilot light), scaled up by the dr-watcher** — kustomize base + `eks`/`gke` overlays | EKS only; both serving (active-active) | DR without paying for idle pods (ADR-012) |
| Data stores | **None** — no Redis, MongoDB, Postgres, Vault; the app turns each feature off when its env var is empty | Full set as in the weather-app project | Nothing stateful to replicate, so DR stays about the app, not data |
| Packaging | **Plain Deployment + Service + HTTPRoute** with kustomize overlays (`gitops/manifests/weather`) | The weather-app Helm chart | That chart needs Argo Rollouts, Vault (VSO) and ServiceMonitor CRDs — none exist here |
| Access | **Public Istio ingress gateway per cluster + `weather-mc.tomerbahar.click`** (was port-forward) | ALB (AWS Load Balancer Controller) | Same ingress on both clouds; needed for DR (ADR-012) |
| API key | Secret created by `bootstrap.sh` from `$API_WEATHER`, in both clusters | Vault / External Secrets | No secret store in this project; key never in git |

## ADR-011: Chaos engineering

**Problem.** Prove the setup survives failures: pods dying, CPU pressure, a slow or broken
cross-cloud link, the monitoring backend going down.

| Option | + | − |
|---|---|---|
| **Chaos Mesh** ✅ | Free, CNCF; experiments are Kubernetes CRDs (fit GitOps); dashboard; pod, network, stress, IO, time faults | Privileged `chaos-daemon` on every node; self-hosted |
| Gremlin | Polished SaaS, safety controls (halt button, blast radius), host/cloud-level attacks | Paid; agent sends data to a SaaS; not Kubernetes-native config |
| LitmusChaos | CNCF, big experiment hub, workflows with checks | Heavier (workflow engine, portal); more setup than this lab needs |

| Choice | Chosen | Alternative | Why |
|---|---|---|---|
| Where | **Both clusters** | EKS only | #5 targets GKE; overhead is small (1 controller + 1 dashboard + 1 daemon per node) |
| How experiments run | **By hand** (`kubectl apply -f chaos/…`) | Synced by Argo CD; Chaos Mesh `Schedule`/`Workflow` | A chaos resource synced by Argo would re-run on every sync/self-heal |
| Dashboard | **On, no auth, port-forward only** | Off (kubectl only); on with RBAC tokens | Lab: easy to watch; never exposed |

**Experiments and results** *(fill in after each run)*

| # | Experiment | Expected | Result |
|---|---|---|---|
| 1 | Kill 1 weather pod (EKS) | Replaced in seconds, other replica serves | |
| 2 | 80% CPU on weather pods, 2 min | CPU spike, app still answers, maybe slower | |
| 3 | +300 ms on an EKS test pod → Prometheus in GKE | `curl` time up by ~0.3 s; shows NetworkChaos works with ambient (tc on the pod, ztunnel in-pod redirect) | |
| 4 | 100% loss on EKS Alloy, 3 min (simulated VPN cut) | `cluster="eks"` series stop, then resume; gap partly back-filled from Alloy's buffer | |
| 5 | Kill Prometheus (GKE) | ~1 min with no data; history lost (no persistence); EKS Alloy retries and resumes | |

## ADR-012: Disaster recovery and failover

**Problem.** Keep the weather app reachable when its pods, its cluster or the whole of AWS fail.

**Context.** The app is stateless (ADR-010), so **RPO = 0**: no data to lose or replicate. DR is only
about running the app somewhere else and moving users there. Config is in Git and infra in Terraform,
so a lost cluster is rebuilt by `bootstrap.sh`.

| Strategy | How | RTO | + | − |
|---|---|---|---|---|
| Backup & restore (Velero) | Restore cluster objects into a new cluster | Hours | Cheapest | Slow; GitOps + Terraform already give the same for a stateless app |
| **Pilot light + watcher** ✅ | GKE has everything except app pods (0 replicas); a watcher in GKE probes EKS and scales GKE up when it's down, back to 0 when EKS recovers | ~3–5 min | No idle app pods; failover logic we own and can explain end to end | Slower than a warm/active copy (detection + pod start + DNS); custom code to maintain |
| Warm standby | GKE runs 1 replica, gets traffic only on failover | ~2–3 min | Standby already warm | Idle capacity |
| Active-active | Both serve all the time; Route 53 weighted 50/50 with health checks | ~2–3 min | No idle capacity; failover path used every day | Both clusters sized for full load; stateful apps would need multi-writer data |

**The watcher** (`gitops/manifests/dr-watcher`, GKE only)

| Choice | Chosen | Alternative | Why |
|---|---|---|---|
| What it checks | **EKS public LB `/healthz`** (internet, via Cloud NAT) | Over the VPN; Route 53 health check status via the AWS API | Same path users take; a VPN outage alone must not trigger a failover (split-brain); no AWS credentials in GKE |
| Where it runs | **Deployment in GKE**, a `curl` loop calling the Kubernetes API | CronJob (1 min minimum); Cloud Scheduler + Cloud Run job; AWS Lambda | Runs on the side that must survive; 10 s checks; tiny |
| When it fails over | **6 failed checks × 10 s = 1 min** | Faster (risk: one bad minute = failover) | Ignores blips |
| Failback | **Automatic after 30 healthy checks = 5 min** | Manual | Hands-off; 5 min of stable EKS avoids flapping |
| Permissions | **Role: get/patch `deployments/scale` on `weather/weather` only** | cluster-admin | Least privilege |
| Argo CD vs watcher | GKE weather replicas are **ignored by Argo CD** (`ignoreDifferences` + `RespectIgnoreDifferences`) | Watcher commits to git | Argo self-heal would reset the watcher's scale; when EKS is down Argo CD is down anyway |
| Startup | **Arms only after EKS was healthy once**; resumes "failed over" if it restarts with GKE replicas > 0 | — | No failover while the stack is still coming up; restart-safe |

| Traffic layer | Chosen | Alternative | Why |
|---|---|---|---|
| DNS | **Route 53 failover records**: EKS PRIMARY, GKE SECONDARY, HTTP health checks on `/healthz` (EKS 3 × 30 s, GKE 2 × 10 s), 60 s TTL | Weighted (active-active); Cloudflare / global LB | Users follow the primary until it's unhealthy; GKE's check is fast so it turns healthy soon after scale-up |
| Mesh | **Weather Service local to each cluster** (not `istio.io/global`) | Global Service with `PreferClose` (mesh fallback to the other cluster) | With a global Service the GKE ingress looks healthy through EKS pods and the EKS ingress through GKE pods during a failover, so the watcher would see EKS "healthy", fail back, and flap |
| Ingress | **Istio ingress `Gateway` in each cluster**, public LB, HTTP only | ALB + GCP HTTP(S) LB; HTTPS with cert-manager | Same config on both clouds; only Route 53 available (no certs) |

**Failure scenarios**

| Failure | What happens | Expected RTO |
|---|---|---|
| EKS weather pods / ingress / whole EKS | Watcher sees 1 min of failures → GKE 0 → 2; Route 53 primary unhealthy, GKE healthy → DNS answers GKE | ~3–5 min |
| EKS back | Route 53 returns to the primary as soon as its check passes; watcher scales GKE to 0 after 5 healthy min | — |
| VPN down | Nothing changes for users (watcher uses the internet); EKS → GKE monitoring stops | — |
| GKE (monitoring, watcher) down | EKS keeps serving; no DR and no observability until GKE is back | — for users |
| EKS (Argo CD) down | Watcher still fails over (it needs only GKE); nothing syncs until EKS is back | as above |
| AWS region down | Same failover; Terraform state (S3) and Route 53 control plane may be unavailable, but Route 53 keeps answering | ~3–5 min |

**Not done (accepted):** second Argo CD in GKE, monitoring copy in EKS, Terraform state outside AWS.

**Drills** (`chaos/06`, `chaos/07`) *(fill in after each run)*

| # | Drill | Expected | Result (measured RTO / errors) |
|---|---|---|---|
| 6 | All EKS weather pods fail 5 min | Failover in ~3–5 min, failback ~5 min after the drill ends | |
| 7 | EKS ingress fails 10 min | Same; public name answers 200 from the GKE IP | |
