data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

locals {
  azs = coalesce(var.azs, slice(data.aws_availability_zones.available.names, 0, 3))

  # Deterministic layout for a /16:
  #   private  /19 x3  -> 10.x.0.0   - 10.x.95.255  (nodes + pods, VPC CNI needs lots of IPs)
  #   public   /24 x3  -> 10.x.96.0  - 10.x.98.255  (NAT gateways, internet-facing ALB/NLB)
  #   intra    /24 x3  -> 10.x.104.0 - 10.x.106.255 (EKS control plane ENIs, no internet route)
  private_subnets = [for i, _ in local.azs : cidrsubnet(var.cidr, 3, i)]
  public_subnets  = [for i, _ in local.azs : cidrsubnet(var.cidr, 8, 96 + i)]
  intra_subnets   = [for i, _ in local.azs : cidrsubnet(var.cidr, 8, 104 + i)]
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "6.7.3"

  name = var.name
  cidr = var.cidr
  azs  = local.azs

  private_subnets = local.private_subnets
  public_subnets  = local.public_subnets
  intra_subnets   = local.intra_subnets

  enable_nat_gateway     = true
  single_nat_gateway     = var.single_nat_gateway
  one_nat_gateway_per_az = !var.single_nat_gateway

  enable_dns_hostnames = true
  enable_dns_support   = true

  # Lock down the default SG/NACL/route table so nothing accidentally uses them.
  manage_default_security_group  = true
  default_security_group_ingress = []
  default_security_group_egress  = []

  public_subnet_tags = {
    "kubernetes.io/role/elb" = "1"
  }

  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = "1"
    # Karpenter's EC2NodeClass selects subnets by this tag.
    "karpenter.sh/discovery" = var.cluster_name
  }

  enable_flow_log                                 = var.enable_flow_logs
  create_flow_log_cloudwatch_log_group            = var.enable_flow_logs
  create_flow_log_cloudwatch_iam_role             = var.enable_flow_logs
  flow_log_max_aggregation_interval               = 60
  flow_log_cloudwatch_log_group_retention_in_days = var.flow_logs_retention_in_days

  tags = var.tags
}

################################################################################
# VPC endpoints
#
# Gateway endpoints for S3 and DynamoDB are free and take image layer pulls
# (ECR stores layers in S3), backups and log shipping off the NAT gateways,
# which bill per GB processed.
################################################################################

locals {
  gateway_endpoints = var.enable_gateway_endpoints ? {
    for svc in ["s3", "dynamodb"] : svc => {
      service         = svc
      service_type    = "Gateway"
      route_table_ids = concat(module.vpc.private_route_table_ids, module.vpc.intra_route_table_ids)
      tags            = { Name = "${var.name}-${svc}" }
    }
  } : {}

  # Interface endpoints cost per AZ-hour plus per GB, so they are opt-in. Worth it for
  # private clusters with heavy ECR/STS traffic, or when egress must not leave the VPC.
  interface_endpoints = {
    for svc in var.interface_endpoints : replace(svc, ".", "_") => {
      service             = svc
      private_dns_enabled = true
      tags                = { Name = "${var.name}-${svc}" }
    }
  }

  endpoints = merge(local.gateway_endpoints, local.interface_endpoints)
}

module "endpoints" {
  source  = "terraform-aws-modules/vpc/aws//modules/vpc-endpoints"
  version = "6.7.3"

  create = length(local.endpoints) > 0

  vpc_id     = module.vpc.vpc_id
  endpoints  = local.endpoints
  subnet_ids = module.vpc.private_subnets

  create_security_group      = length(local.interface_endpoints) > 0
  security_group_name_prefix = "${var.name}-vpce-"
  security_group_description = "HTTPS from inside the VPC to interface endpoints"
  security_group_rules = {
    https_from_vpc = {
      description = "HTTPS from the VPC"
      cidr_blocks = [var.cidr]
    }
  }

  tags = var.tags
}
