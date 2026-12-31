# Runbook: one Availability Zone impaired

Signals: elevated 5xx or latency from targets in one AZ only, AWS Health event for
the region, nodes in one zone `NotReady`, EBS volumes in one zone stuck.

```bash
kubectl get nodes -L topology.kubernetes.io/zone --no-headers | awk '{print $2, $NF}' | sort | uniq -c
kubectl get pods -A -o wide --field-selector=status.phase!=Running | head -50
```

## 1. Shift traffic away from the AZ (minutes)

ARC zonal shift is enabled on the cluster (`zonal_shift_enabled = true`) and must
also be enabled on the load balancers (ALB/NLB attribute
`zonal_shift.config.enabled`, set via the Load Balancer Controller annotation
`service.beta.kubernetes.io/aws-load-balancer-attributes` /
`alb.ingress.kubernetes.io/load-balancer-attributes`).

```bash
# Cluster: EKS stops sending pod-to-pod traffic via Services to endpoints in the zone
aws arc-zonal-shift start-zonal-shift \
  --resource-identifier <cluster-arn> \
  --away-from euw1-az2 --expires-in 3h \
  --comment "AZ impairment, incident <id>"

# Each load balancer
aws arc-zonal-shift start-zonal-shift \
  --resource-identifier <alb-or-nlb-arn> \
  --away-from euw1-az2 --expires-in 3h --comment "incident <id>"
```

Zone IDs (`euw1-az2`) are not zone names (`eu-west-1b`); the mapping differs per
account: `aws ec2 describe-availability-zones --query 'AvailabilityZones[].[ZoneName,ZoneId]'`.

A zonal shift expires on its own (max 3 days); extend it with `update-zonal-shift`.

## 2. Stop scheduling new capacity in the AZ

Karpenter keeps trying the impaired zone while instance launches succeed there.
Restrict the NodePool temporarily (Argo CD owns nothing here; this NodePool is
from the Terraform-managed chart, so revert it the same way afterwards):

```bash
kubectl patch nodepool default --type json -p '[{"op":"add","path":"/spec/template/spec/requirements/-",
  "value":{"key":"topology.kubernetes.io/zone","operator":"NotIn","values":["eu-west-1b"]}}]'
```

Do **not** drain the nodes in the zone if they are reachable and pods are healthy:
draining moves load onto the remaining two zones and is irreversible until recovery.
With the zone spread in `examples/workload-resilience`, the remaining zones already
hold two thirds of the replicas.

## 3. Stateful workloads

- EBS volumes are zonal: pods with PVCs in the impaired zone cannot move. Fail over at
  the application level (CloudNativePG/RDS replicas in another zone), not by force-deleting pods.
- Check the database primary's zone first; if it is in the impaired zone, promote a replica.

## 4. If two zones are affected

Treat it as a regional incident: fail over to prod-dr (see
[gitops-multicluster-dr](https://github.com/ozy31/gitops-multicluster-dr)).

## Recovery

1. Remove the NodePool zone restriction (re-apply the chart: `terragrunt apply` in `live/prod/karpenter`).
2. Wait for nodes in the zone to be Ready and pods rebalanced (Karpenter does not
   rebalance on its own; a rollout restart of the spread workloads does).
3. Cancel the zonal shifts: `aws arc-zonal-shift cancel-zonal-shift --zonal-shift-id <id>`.
4. Watch per-AZ target health for 30 minutes before closing the incident.
