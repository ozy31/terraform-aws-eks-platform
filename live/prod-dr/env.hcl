# Production DR in a second region. Same shape as prod so failover is a traffic
# decision, not a capacity scramble; Karpenter keeps idle cost close to the
# system node group until workloads actually land here.
locals {
  environment    = "prod-dr"
  aws_region     = "eu-central-1"
  aws_account_id = "222222222222" # placeholder, same account as prod

  cluster_name       = "eks-prod-dr"
  kubernetes_version = "1.34"
  vpc_cidr           = "10.40.0.0/16" # non-overlapping with prod for future peering/TGW
  single_nat_gateway = false

  deletion_protection     = true
  admin_principal_arns    = ["arn:aws:iam::222222222222:role/platform-admin"]
  readonly_principal_arns = ["arn:aws:iam::222222222222:role/sre-readonly"]

  system_node_group = {
    instance_types = ["m7i.large", "m6i.large"]
    min_size       = 3
    max_size       = 5
    desired_size   = 3
  }

  karpenter = {
    node_os        = "bottlerocket"
    capacity_types = ["spot", "on-demand"]
    cpu_limit      = 1000

    # Traffic follows the working day, so do not repack nodes for cost while users are
    # on the site. Karpenter schedules are UTC: 06:00-19:00 UTC covers 07:00-20:00 CET
    # in winter (08:00-21:00 in summer). Drift and expiry (security, new AMIs) still roll
    # one node at a time; at night consolidation may take 20% at once.
    disruption_budgets = [
      { nodes = "0", reasons = ["Underutilized"], schedule = "0 6 * * mon-fri", duration = "13h" },
      { nodes = "1", reasons = ["Drifted", "Expired"] },
      { nodes = "20%" },
    ]

    # On-demand pool for flows that must not be reclaimed mid-request.
    critical_pool = { enabled = true, cpu_limit = 200 }
  }

  route53_zone_arns  = ["arn:aws:route53:::hostedzone/Z0000000000000000EUC1"] # placeholder
  dns_domain_filters = ["euc1.prod.example.com"]

  argocd_ha            = true
  gitops_repo_url      = "https://github.com/ozy31/gitops-multicluster-dr.git"
  gitops_repo_revision = "main"
}
