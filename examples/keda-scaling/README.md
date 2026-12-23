# KEDA scaling examples

KEDA is installed by `modules/platform-addons` (`enable_keda = true`). These
manifests show the scaling patterns that platform is meant for. They are not
applied by Terraform: they belong in the application's chart or GitOps repo.

| File | Pattern | Why not plain HPA on CPU |
| --- | --- | --- |
| `web-requests-per-pod.yaml` | Datadog requests/s per pod + a business-hours floor in the market's time zone + CPU backstop | PHP-FPM workers wait on I/O; CPU stays low while requests queue |
| `queue-worker.yaml` | SQS backlog per replica, scale to zero | Backlog is the work; CPU says nothing about how much is waiting |
| `datadog-auth.yaml` | One `ClusterTriggerAuthentication` for the Datadog API | Teams reference it instead of copying keys into every namespace |

Notes:

- KEDA creates and owns the HPA. Do not ship an HPA for the same Deployment.
- With several triggers, the highest replica count wins. The cron trigger is
  a floor, not a schedule.
- The Datadog scaler counts against the Datadog API rate limit. With many
  ScaledObjects, consider the Datadog Cluster Agent as an external metrics
  provider (`useClusterAgentProxy: "true"`) instead of polling per object.
- Karpenter adds the nodes. Keep `maxReplicaCount × requests` inside the
  NodePool `limits`, or Karpenter will stop at the limit and pods stay Pending.

CI validates these files against the KEDA CRD schemas with kubeconform.
