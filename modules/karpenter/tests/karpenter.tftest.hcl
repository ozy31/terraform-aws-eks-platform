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
  cluster_name     = "test-eks"
  cluster_endpoint = "https://ABCDEF.gr7.eu-west-1.eks.amazonaws.com"
}

run "default_budget" {
  command = plan

  assert {
    condition     = length(local.disruption_budgets) == 1 && local.disruption_budgets[0] == { nodes = "10%" }
    error_message = "Default budget is 10% of nodes with no schedule."
  }

  assert {
    condition     = yamldecode(helm_release.karpenter_resources.values[0]).criticalPool.enabled == false
    error_message = "The critical pool is opt-in."
  }
}

run "unset_budget_fields_are_dropped" {
  command = plan

  variables {
    disruption_budgets = [
      { nodes = "10%" },
      { nodes = "0", schedule = "0 7 * * mon-fri", duration = "11h", reasons = ["Underutilized"] },
    ]
  }

  assert {
    condition     = keys(local.disruption_budgets[0]) == ["nodes"]
    error_message = "Optional fields that are null must not be rendered."
  }

  assert {
    condition     = local.disruption_budgets[1].schedule == "0 7 * * mon-fri" && local.disruption_budgets[1].duration == "11h"
    error_message = "Set fields are passed through."
  }
}

run "controller_pinned_to_system_nodes" {
  command = plan

  assert {
    condition     = yamldecode(helm_release.karpenter.values[0]).nodeSelector["karpenter.sh/controller"] == "true"
    error_message = "Karpenter must never run on nodes it manages."
  }

  assert {
    condition     = yamldecode(helm_release.karpenter.values[0]).dnsPolicy == "Default"
    error_message = "Karpenter must resolve DNS without CoreDNS."
  }
}

run "critical_pool_enabled" {
  command = plan

  variables {
    critical_pool = { enabled = true, cpu_limit = 64 }
  }

  assert {
    condition     = yamldecode(helm_release.karpenter_resources.values[0]).criticalPool.cpuLimit == "64"
    error_message = "critical_pool.cpu_limit is rendered into the chart values."
  }
}

run "rejects_unknown_capacity_type" {
  command = plan

  variables {
    capacity_types = ["spot", "preemptible"]
  }

  expect_failures = [var.capacity_types]
}

run "rejects_unknown_os" {
  command = plan

  variables {
    node_os = "ubuntu"
  }

  expect_failures = [var.node_os]
}

run "rejects_day_unit" {
  command = plan

  variables {
    expire_after = "30d"
  }

  expect_failures = [var.expire_after]
}

run "allows_never_expire" {
  command = plan

  variables {
    expire_after = "Never"
  }
}

run "rejects_bare_number" {
  command = plan

  variables {
    consolidate_after = "60"
  }

  expect_failures = [var.consolidate_after]
}

run "kubelet_unset_by_default" {
  command = plan

  assert {
    condition     = yamldecode(helm_release.karpenter_resources.values[0]).nodeClass.kubelet == null
    error_message = "No kubelet block unless configured."
  }
}

run "kubelet_fields_renamed_and_nulls_dropped" {
  command = plan

  variables {
    kubelet = {
      system_reserved = { cpu = "100m", memory = "300Mi" }
      eviction_hard   = { "memory.available" = "5%" }
    }
  }

  assert {
    condition     = yamldecode(helm_release.karpenter_resources.values[0]).nodeClass.kubelet.systemReserved.memory == "300Mi"
    error_message = "system_reserved is rendered as systemReserved."
  }

  assert {
    condition     = !contains(keys(local.kubelet), "maxPods")
    error_message = "Unset fields are not rendered."
  }
}

run "rejects_inverted_gc_thresholds" {
  command = plan

  variables {
    kubelet = { image_gc_high_threshold_pct = 70, image_gc_low_threshold_pct = 80 }
  }

  expect_failures = [var.kubelet]
}
