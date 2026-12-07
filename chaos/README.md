# Chaos experiments

Applied by hand (not Argo CD, it would re-run them on every sync). Each file has its command at the top.
Re-run one: `kubectl delete -f <file>` then `apply` again. Stop one early: `kubectl delete -f <file>`.

Dashboard: `kubectl --context eks -n chaos-mesh port-forward svc/chaos-dashboard 2333:2333` → http://localhost:2333

| # | File | Cluster | Tests |
|---|---|---|---|
| 1 | 01-weather-pod-kill.yaml | eks | Deployment self-healing |
| 2 | 02-weather-cpu-stress.yaml | eks | CPU pressure on the app |
| 3 | 03-cross-cloud-delay.yaml | eks | Latency on the EKS → GKE path |
| 4 | 04-cross-cloud-cut.yaml | eks | Losing the cross-cloud link |
| 5 | 05-prometheus-kill.yaml | gke | Monitoring backend failure |

Results go in `docs/decisions.md` (ADR-011).
