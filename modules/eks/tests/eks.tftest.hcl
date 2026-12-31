# Plan-only tests with mocked providers: no credentials, no account, nothing created.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition  = "aws"
      dns_suffix = "amazonaws.com"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "111122223333"
      arn        = "arn:aws:iam::111122223333:role/terraform"
    }
  }

  mock_data "aws_iam_session_context" {
    defaults = {
      issuer_arn = "arn:aws:iam::111122223333:role/terraform"
    }
  }
}

mock_provider "tls" {}
mock_provider "time" {}
mock_provider "cloudinit" {}
mock_provider "null" {}

variables {
  cluster_name = "test-eks"
  vpc_id       = "vpc-0123456789abcdef0"
  subnet_ids   = ["subnet-aaaa", "subnet-bbbb", "subnet-cccc"]

  admin_principal_arns    = ["arn:aws:iam::111122223333:role/platform-admin"]
  readonly_principal_arns = ["arn:aws:iam::111122223333:role/developer", "arn:aws:iam::111122223333:role/oncall"]
}

run "access_entries_from_principal_lists" {
  command = plan

  assert {
    condition     = length(local.admin_access_entries) == 1 && length(local.readonly_access_entries) == 2
    error_message = "One access entry per principal."
  }

  assert {
    condition = alltrue([
      for e in values(local.admin_access_entries) :
      e.policy_associations.admin.policy_arn == "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
    ])
    error_message = "Admin principals get AmazonEKSClusterAdminPolicy."
  }

  assert {
    condition = alltrue([
      for e in values(local.readonly_access_entries) :
      e.policy_associations.view.policy_arn == "arn:aws:eks::aws:cluster-access-policy/AmazonEKSViewPolicy"
    ])
    error_message = "Read-only principals get AmazonEKSViewPolicy."
  }
}

run "no_principals_no_entries" {
  command = plan

  variables {
    admin_principal_arns    = []
    readonly_principal_arns = []
  }

  assert {
    condition     = length(local.admin_access_entries) + length(local.readonly_access_entries) == 0
    error_message = "Empty principal lists must not create access entries."
  }
}

run "al2023_data_device" {
  command = plan

  assert {
    condition     = local.system_ng_data_device == "/dev/xvda"
    error_message = "AL2023 keeps container data on the root volume."
  }
}

run "bottlerocket_data_device" {
  command = plan

  variables {
    system_node_group = { ami_type = "BOTTLEROCKET_x86_64" }
  }

  assert {
    condition     = local.system_ng_data_device == "/dev/xvdb"
    error_message = "Bottlerocket keeps container data on /dev/xvdb."
  }
}

run "rejects_patch_version" {
  command = plan

  variables {
    kubernetes_version = "1.34.2"
  }

  expect_failures = [var.kubernetes_version]
}

run "rejects_world_open_api" {
  command = plan

  variables {
    endpoint_public_access       = true
    endpoint_public_access_cidrs = ["0.0.0.0/0"]
  }

  expect_failures = [var.endpoint_public_access_cidrs]
}

run "allows_office_cidr" {
  command = plan

  variables {
    endpoint_public_access       = true
    endpoint_public_access_cidrs = ["203.0.113.0/24"]
  }
}

run "rejects_unknown_support_type" {
  command = plan

  variables {
    support_type = "LTS"
  }

  expect_failures = [var.support_type]
}

run "rejects_desired_above_max" {
  command = plan

  variables {
    system_node_group = { desired_size = 5, max_size = 4 }
  }

  expect_failures = [var.system_node_group]
}

run "rejects_single_system_node" {
  command = plan

  variables {
    system_node_group = { min_size = 1, desired_size = 1 }
  }

  expect_failures = [var.system_node_group]
}
