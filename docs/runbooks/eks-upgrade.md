# Runbook: EKS minor version upgrade

One minor version at a time (EKS does not skip). Order: **dev → prod-dr → prod**,
with at least a few days of soak in between. prod-dr goes before prod so the
failover target is never on an older version than the primary.

## 1. Before you start (a week ahead)

- Read the EKS release notes and the upstream Kubernetes changelog for removed APIs.
- Find workloads still using removed APIs:
  - EKS console → cluster → **Upgrade insights**, or
    `aws eks list-insights --cluster-name <name> --filter categories=UPGRADE_READINESS`
  - `kubectl get --raw /metrics | grep apiserver_requested_deprecated_apis`
- Check every Helm chart Argo CD manages for support of the target version
  (Karpenter, AWS Load Balancer Controller, cert-manager, KEDA, the observability stack).
  Karpenter in particular has a compatibility matrix: upgrade Karpenter **first** if needed.
- Confirm PodDisruptionBudgets will not block draining: a PDB with
  `maxUnavailable: 0` or `minAvailable` equal to the replica count stops node rotation.
  `kubectl get pdb -A -o wide` and look for `ALLOWED DISRUPTIONS = 0`.
- Check `support_type` (this repo defaults to `STANDARD`): if the current version
  is near end of standard support, AWS will upgrade the control plane for you. Don't wait for that.

## 2. Control plane

```bash
# live/<env>/env.hcl
kubernetes_version = "1.35"

cd live/<env>/eks
terragrunt plan     # expect: aws_eks_cluster version change + addon updates, no replacement
terragrunt apply
```

Control plane upgrades take ~10–15 minutes and the API stays available. Nothing
is drained yet; nodes keep running the old kubelet (n-3 skew is allowed).

Watch: `kubectl get --raw /readyz?verbose`, Argo CD sync status, control plane
`api` and `audit` logs in CloudWatch for 5xx bursts.

## 3. Managed addons

Unpinned addons (`addon_versions` empty) move to the default version for the new
minor in the same apply. If you pin them, bump the pins in the same change:

```bash
aws eks describe-addon-versions --kubernetes-version 1.35 \
  --addon-name vpc-cni --query 'addons[0].addonVersions[0].addonVersion'
```

Order matters if done by hand: `vpc-cni` → `kube-proxy` → `coredns` → `aws-ebs-csi-driver`.

## 4. System node group

The managed node group follows `kubernetes_version` and rolls one node at a time
(`max_unavailable = 1`). CoreDNS and the Karpenter controller run here with two
replicas each, so one node at a time keeps both available.

## 5. Karpenter nodes

Nothing to apply. With `amiAliasVersion = "latest"`, Karpenter sees the new AMI
for the new kubelet version, marks nodes as **drifted** and replaces them,
respecting the NodePool disruption budgets (in prod: business-hours budget).
With a pinned alias, bump `ami_alias_version` in the same change.

Watch:

```bash
kubectl get nodeclaims -o wide
kubectl get nodes -L karpenter.sh/nodepool,node.kubernetes.io/instance-type -o wide
kubectl -n kube-system logs deploy/karpenter -f | grep -E 'drift|disrupt'
```

If drift is stuck, it is almost always a PDB (`kubectl get events -A | grep -i evict`).

## 6. Verify

- All nodes on the new version: `kubectl get nodes -o custom-columns=NAME:.metadata.name,VER:.status.nodeInfo.kubeletVersion`
- No pods stuck: `kubectl get pods -A --field-selector=status.phase!=Running,status.phase!=Succeeded`
- Synthetic checks and SLO dashboards flat for an hour before moving to the next environment.

## Rollback

There is no control plane downgrade in EKS. "Rollback" means:

- Workloads: revert the Argo CD change.
- Nodes: pin `ami_alias_version` to the previous AMI to stop rotation.
- Region-level: fail over to prod-dr (still on the previous version only if you have not
  upgraded it yet; that is the argument for upgrading prod-dr *first* only once dev
  has soaked).
