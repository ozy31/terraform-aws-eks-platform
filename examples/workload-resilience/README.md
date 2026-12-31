# Workload resilience on this platform

What a Deployment needs so that the platform's own automation (Karpenter
consolidation and drift, spot interruptions, EKS upgrades, ARC zonal shift)
never takes it down.

| File | What it shows |
|---|---|
| `priority-classes.yaml` | `user-facing` preempts `batch` when capacity is short; `batch` never preempts. |
| `web.yaml` | Zone-spread (hard) + node-spread (soft), PDB, readiness + preStop drain, opt-in to the on-demand critical NodePool. |

Checks before going to prod:

- `kubectl get pdb -A` shows `ALLOWED DISRUPTIONS` ≥ 1 for every app. A PDB stuck at
  0 blocks node rotation for the whole cluster (see `docs/runbooks/eks-upgrade.md`).
- Replicas ≥ number of zones for anything that must survive an AZ loss.
- `terminationGracePeriodSeconds` > preStop sleep + the app's own shutdown time.
- Spot is fine for stateless web pods with these settings; keep singletons and long
  jobs on the critical pool or on-demand.

Validated with `kubeconform -strict` in CI; applied to no cluster from this repo.
