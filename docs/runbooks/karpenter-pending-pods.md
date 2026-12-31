# Runbook: pods stuck Pending / Karpenter not launching nodes

## Triage (2 minutes)

```bash
kubectl get pods -A --field-selector=status.phase=Pending
kubectl describe pod <pod> -n <ns> | sed -n '/Events/,$p'
kubectl get nodeclaims -o wide
kubectl -n kube-system logs deploy/karpenter --since=15m | grep -iE 'error|could not|insufficient|limit'
```

Karpenter only reacts to pods the scheduler marked `Unschedulable`. If the pod
event is something else (`ImagePullBackOff`, PVC not bound, init container
failing), this is not a capacity problem.

## Common causes

| Symptom in Karpenter logs / events | Cause | Fix |
|---|---|---|
| `all available instance types exceed limits for nodepool` | NodePool `cpuLimit`/`memoryLimit` reached | Expected circuit breaker. Check for a runaway HPA/KEDA scaler first; raise `cpu_limit` only if the load is real. |
| `incompatible requirements` / `no instance type satisfied` | Pod `nodeSelector`/affinity asks for something the NodePool does not offer (arch, instance family, zone) | Fix the workload, or add the requirement to the NodePool. |
| Pod has no toleration for `workload-class=critical` but selects it | Opted into the critical pool incorrectly | Add both the toleration and the nodeSelector (see `modules/karpenter` README). |
| `InsufficientInstanceCapacity` / `UnfulfillableCapacity` | Spot (or on-demand) capacity exhausted for the allowed types | Widen `instance_categories` / lower `instance_generation_greater_than`; with `spot,on-demand` Karpenter falls back to on-demand automatically. |
| NodeClaim `Launched` but never `Registered` | Node cannot join: wrong node role, missing access entry, subnet without route to the API, or user-data error | Check the instance console output (EC2 → Actions → Monitor → Get system log). The access entry for the node role is created by the Karpenter module. |
| `no subnets found` / `no security groups found` | Discovery tags missing | Subnets and the node SG must carry `karpenter.sh/discovery = <cluster>` (set by the vpc and eks modules). |
| Pod pending with `didn't match pod topology spread constraints` | `whenUnsatisfiable: DoNotSchedule` with fewer zones available | Karpenter will launch in the missing zone if allowed; check the zone list in the NodePool and subnet tags. |
| Pod pending on a PVC in another AZ | EBS volumes are zonal | Use `volumeBindingMode: WaitForFirstConsumer` on the StorageClass. |

## Spot interruptions

Interruption, rebalance and scheduled-change events go to the SQS queue the
module creates; Karpenter cordons and drains the node ahead of the two-minute
reclaim and launches a replacement in parallel.

```bash
kubectl get events -A --field-selector reason=SpotInterrupted
kubectl -n kube-system logs deploy/karpenter | grep -i interruption
```

If interruption events are **not** showing up, check that the
`interruptionQueue` setting matches the queue name and that the EventBridge rules
exist (`aws events list-rules --name-prefix Karpenter`).

High interruption rates for one instance family: remove it from the NodePool or
widen the family list so the price-capacity-optimized allocator has more pools.

## Nodes not scaling down

- `kubectl get nodeclaims -o yaml | grep -A3 'type: Consolidatable'`
- Pods with `karpenter.sh/do-not-disrupt: "true"`, pods without a controller,
  and PDBs with zero allowed disruptions block consolidation.
- The disruption budget may be `0` right now (prod business hours schedule).

## Escalation

If the controller itself is down: it runs on the system node group, two replicas,
leader-elected. `kubectl -n kube-system get pods -l app.kubernetes.io/name=karpenter -o wide`.
Existing nodes keep running without it; only scaling stops.
