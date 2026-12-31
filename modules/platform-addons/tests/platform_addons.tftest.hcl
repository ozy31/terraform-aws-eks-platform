# Plan-only tests with mocked providers: no credentials, no cluster, nothing installed.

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
    }
  }

  mock_data "aws_region" {
    defaults = {
      region = "eu-west-1"
    }
  }
}

mock_provider "helm" {}

variables {
  cluster_name = "prod-euw1"
  vpc_id       = "vpc-0123456789abcdef0"
}

run "everything_on_by_default" {
  command = plan

  assert {
    condition = alltrue([
      length(helm_release.aws_load_balancer_controller) == 1,
      length(helm_release.external_dns) == 1,
      length(helm_release.cert_manager) == 1,
      length(helm_release.keda) == 1,
      length(helm_release.metrics_server) == 1,
      length(helm_release.argocd) == 1,
      length(helm_release.argocd_root_app) == 1,
    ])
    error_message = "All addons are enabled by default."
  }
}

run "lbc_gets_region_and_vpc_explicitly" {
  command = plan

  # IMDS hop limit 1: the controller cannot discover these from the node.
  assert {
    condition     = yamldecode(helm_release.aws_load_balancer_controller[0].values[0]).region == "eu-west-1"
    error_message = "Region must be passed to the Load Balancer Controller."
  }

  assert {
    condition     = yamldecode(helm_release.aws_load_balancer_controller[0].values[0]).vpcId == "vpc-0123456789abcdef0"
    error_message = "VPC ID must be passed to the Load Balancer Controller."
  }
}

run "external_dns_owner_is_the_cluster" {
  command = plan

  assert {
    condition     = yamldecode(helm_release.external_dns[0].values[0]).txtOwnerId == "prod-euw1"
    error_message = "Primary and DR must use different TXT owner IDs."
  }

  assert {
    condition     = yamldecode(helm_release.external_dns[0].values[0]).policy == "upsert-only"
    error_message = "external-dns never deletes records by default."
  }
}

run "gitops_root_path_defaults_to_cluster" {
  command = plan

  assert {
    condition     = yamldecode(helm_release.argocd_root_app[0].values[0]).applications.root.source.path == "clusters/prod-euw1"
    error_message = "The root app points at clusters/<cluster_name> unless overridden."
  }
}

run "argocd_ha" {
  command = plan

  variables {
    argocd_ha = true
  }

  assert {
    condition     = yamldecode(helm_release.argocd[0].values[0]).server.replicas == 2
    error_message = "HA runs two argocd-server replicas."
  }
}

run "addons_can_be_disabled" {
  command = plan

  variables {
    enable_external_dns = false
    enable_argocd       = false
  }

  assert {
    condition     = length(helm_release.external_dns) == 0 && length(module.external_dns_pod_identity) == 0
    error_message = "Disabling external-dns also drops its Pod Identity role."
  }

  assert {
    condition     = length(helm_release.argocd_root_app) == 0
    error_message = "No root app without Argo CD."
  }
}
