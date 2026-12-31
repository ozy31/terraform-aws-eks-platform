# Plan-only tests with a mocked AWS provider: no credentials, no account, nothing created.
# They pin the subnet layout and the inputs that are easy to break in a refactor.

mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = {
      names    = ["eu-west-1a", "eu-west-1b", "eu-west-1c", "eu-west-1d"]
      zone_ids = ["euw1-az1", "euw1-az2", "euw1-az3", "euw1-az4"]
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
}

variables {
  name         = "test"
  cidr         = "10.30.0.0/16"
  cluster_name = "test-eks"
}

run "subnet_layout_is_deterministic" {
  command = plan

  assert {
    condition     = tolist(output.azs) == tolist(["eu-west-1a", "eu-west-1b", "eu-west-1c"])
    error_message = "Defaults to the first three available AZs."
  }

  assert {
    condition     = tolist(local.private_subnets) == tolist(["10.30.0.0/19", "10.30.32.0/19", "10.30.64.0/19"])
    error_message = "Private subnets must be /19s from the bottom of the VPC."
  }

  assert {
    condition     = tolist(local.public_subnets) == tolist(["10.30.96.0/24", "10.30.97.0/24", "10.30.98.0/24"])
    error_message = "Public subnets must start at x.96.0/24."
  }

  assert {
    condition     = tolist(local.intra_subnets) == tolist(["10.30.104.0/24", "10.30.105.0/24", "10.30.106.0/24"])
    error_message = "Intra subnets must start at x.104.0/24."
  }
}

run "one_nat_gateway_per_az_by_default" {
  command = plan

  assert {
    condition     = length(module.vpc.natgw_ids) == 3
    error_message = "Production default is one NAT gateway per AZ."
  }
}

run "single_nat_gateway_for_non_prod" {
  command = plan

  variables {
    single_nat_gateway = true
  }

  assert {
    condition     = length(module.vpc.natgw_ids) == 1
    error_message = "single_nat_gateway must create exactly one NAT gateway."
  }
}

run "discovery_tags_on_private_subnets" {
  command = plan

  assert {
    condition = alltrue([
      for s in module.vpc.private_subnet_objects : s.tags["karpenter.sh/discovery"] == "test-eks"
      && s.tags["kubernetes.io/role/internal-elb"] == "1"
    ])
    error_message = "Private subnets need the Karpenter discovery and internal-elb tags."
  }

  assert {
    condition     = alltrue([for s in module.vpc.public_subnet_objects : s.tags["kubernetes.io/role/elb"] == "1"])
    error_message = "Public subnets need the elb tag for internet-facing load balancers."
  }
}

run "gateway_endpoints_by_default" {
  command = plan

  assert {
    condition     = toset(keys(local.gateway_endpoints)) == toset(["dynamodb", "s3"])
    error_message = "S3 and DynamoDB gateway endpoints are created by default."
  }

  assert {
    condition     = length(module.endpoints.endpoints) == 2
    error_message = "Two gateway endpoints are planned."
  }
}

run "gateway_endpoints_off" {
  command = plan

  variables {
    enable_gateway_endpoints = false
  }

  assert {
    condition     = length(module.endpoints.endpoints) == 0
    error_message = "No endpoints when disabled."
  }
}

run "interface_endpoints_opt_in" {
  command = plan

  variables {
    interface_endpoints = ["ecr.api", "ecr.dkr", "sts"]
  }

  assert {
    condition     = length(module.endpoints.endpoints) == 5
    error_message = "Two gateway plus three interface endpoints."
  }

  assert {
    condition     = contains(keys(local.interface_endpoints), "ecr_dkr")
    error_message = "Interface endpoint keys use underscores."
  }
}

run "rejects_full_service_name" {
  command = plan

  variables {
    interface_endpoints = ["com.amazonaws.eu-west-1.sts"]
  }

  expect_failures = [var.interface_endpoints]
}

run "rejects_non_16_cidr" {
  command = plan

  variables {
    cidr = "10.30.0.0/20"
  }

  expect_failures = [var.cidr]
}

run "rejects_two_azs" {
  command = plan

  variables {
    azs = ["eu-west-1a", "eu-west-1b"]
  }

  expect_failures = [var.azs]
}
