# Accounts Celery workers and Flower on tb-dev, tb-stage and tb-prod, namespace accounts
# (platform-infrastructure#1945).
#
# Flower's own /metrics is not scraped on these clusters, so these rules use kube-state-metrics
# Deployment availability. Routing (alerting.tf): tb-prod Celery pages and tb-prod Flower is
# low-urgency PagerDuty, both also posted to Slack by PagerDuty. tb-stage goes to Slack only, once
# var.accounts_stage_slack_enabled is set, and is muted until then. tb-dev notifies no one.
#
# Before editing:
#   - accounts-celery has no readiness probe, so a crash-looping pod counts as available for a few
#     seconds after each restart. A plain `available == 0` would reset `for` on every restart, so the
#     rules use the median over 10m: zero for most of the window. Recreate rollouts (1-2m at 0) stay
#     below it.
#   - On tb-prod, AccountsProdCeleryUnavailable pages for accounts-celery and accounts-celery-critical,
#     and accounts-celery-low gets a warning rule. Crash-loop and OOM rules in other files still page
#     for every accounts container.
#   - The provider pairs rules with their Grafana UIDs by list position. Add new rule names to the end
#     of accounts_celery_rule_order, never in the middle.
#   - A missing series reads as OK. AccountsProdCeleryMetricsMissing warns when the tb-prod Celery
#     series disappear; AccountsProdDeploymentUnavailable pages when tb-prod kube-state-metrics is gone.

locals {
  accounts_celery_envs = {
    Dev   = { cluster = "mzla-eks-tb-dev01", env = "tb-dev", celery_severity = "warning", celery_for = "10m", celery_deployments = "accounts-celery.*" }
    Stage = { cluster = "mzla-eks-tb-stage01", env = "tb-stage", celery_severity = "warning", celery_for = "10m", celery_deployments = "accounts-celery.*" }
    Prod  = { cluster = "mzla-eks-tb-prod01", env = "tb-prod", celery_severity = "page", celery_for = "5m", celery_deployments = "accounts-celery|accounts-celery-critical" }
  }

  accounts_celery_triage = "Check `kubectl -n accounts get pods,events` and `kubectl -n accounts logs --previous` on the pods. If accounts-web is down too, look for a shared cause (nodes, database, broker) first."

  accounts_celery_rules = merge([
    for suffix, e in local.accounts_celery_envs : {
      "Accounts${suffix}CeleryUnavailable" = {
        cluster     = e.cluster
        deployments = e.celery_deployments
        severity    = e.celery_severity
        for         = e.celery_for
        summary     = "Accounts Celery on ${e.env} has a worker Deployment with no available replicas"
        detail      = "Celery Deployment {{ $labels.deployment }} in namespace accounts on ${e.cluster} wants at least one replica but has had none available for most of the last 10 minutes. Tasks on its queues are not being processed. Paddle webhooks and mailbox activation run on accounts-celery-critical, or on accounts-celery where no per-queue workers run. ${local.accounts_celery_triage} A deliberate scale to zero does not match."
      }
      "Accounts${suffix}FlowerUnavailable" = {
        cluster     = e.cluster
        deployments = "accounts-flower"
        severity    = "warning"
        for         = "10m"
        summary     = "Accounts Flower on ${e.env} has no available replicas"
        detail      = "The accounts-flower Deployment in namespace accounts on ${e.cluster} has had no available replicas for most of the last 10 minutes. Only the Flower UI is affected; Accounts${suffix}CeleryUnavailable covers the workers. ${local.accounts_celery_triage}"
      }
    }
  ]...)

  accounts_celery_rules_added = {
    AccountsProdCeleryLowUnavailable = {
      cluster     = "mzla-eks-tb-prod01"
      deployments = "accounts-celery-low"
      severity    = "warning"
      for         = "10m"
      summary     = "Accounts Celery on tb-prod: accounts-celery-low has no available replicas"
      detail      = "The accounts-celery-low Deployment in namespace accounts on mzla-eks-tb-prod01 has had no available replicas for most of the last 10 minutes. Telemetry tasks on the low queue are not being processed; Paddle webhooks and mailbox activation run on accounts-celery-critical. ${local.accounts_celery_triage}"
    }
    AccountsProdCeleryMetricsMissing = {
      cluster     = "mzla-eks-tb-prod01"
      deployments = "accounts-celery|accounts-celery-critical"
      absent      = true
      severity    = "warning"
      for         = "5m"
      summary     = "Accounts Celery on tb-prod has no kube-state-metrics data"
      detail      = "kube-state-metrics has reported no accounts-celery or accounts-celery-critical Deployment in namespace accounts on mzla-eks-tb-prod01 for 15 minutes, so AccountsProdCeleryUnavailable cannot fire. If the Deployments were renamed or removed, update deployments in alerting-accounts-celery.tf. If kube-state-metrics itself is gone, AccountsProdDeploymentUnavailable is paging. AccountsProdCeleryDefaultQueueStalled still pages if tasks stop running."
    }
  }

  accounts_celery_rule_order = [
    "AccountsDevCeleryUnavailable",
    "AccountsDevFlowerUnavailable",
    "AccountsProdCeleryUnavailable",
    "AccountsProdFlowerUnavailable",
    "AccountsStageCeleryUnavailable",
    "AccountsStageFlowerUnavailable",
    "AccountsProdCeleryLowUnavailable",
    "AccountsProdCeleryMetricsMissing",
  ]
  accounts_celery_rules_all = merge(local.accounts_celery_rules, local.accounts_celery_rules_added)
  accounts_celery_rule_list = [
    for name in local.accounts_celery_rule_order : merge(local.accounts_celery_rules_all[name], { name = name })
  ]
}

resource "grafana_rule_group" "accounts_celery_flower" {
  name               = "accounts-celery-flower"
  folder_uid         = grafana_folder.accounts.uid
  interval_seconds   = 60
  disable_provenance = true

  lifecycle {
    precondition {
      condition     = length(local.accounts_celery_rule_order) == length(distinct(local.accounts_celery_rule_order)) && toset(local.accounts_celery_rule_order) == toset(keys(local.accounts_celery_rules_all))
      error_message = "accounts_celery_rule_order must list every Accounts Celery and Flower rule exactly once."
    }
  }

  dynamic "rule" {
    for_each = local.accounts_celery_rule_list
    content {
      name           = rule.value.name
      condition      = "C"
      for            = rule.value.for
      no_data_state  = "OK"
      exec_err_state = "Error"
      labels = {
        severity = rule.value.severity
        cluster  = rule.value.cluster
        service  = "accounts"
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = rule.value.severity == "page" ? "${local.tb_prod_runbook}#${lower(rule.value.name)}" : "https://github.com/thunderbird/platform-infrastructure/issues/1945"
      }

      data {
        ref_id         = "A"
        datasource_uid = var.prometheus_datasource_uid
        relative_time_range {
          from = 600
          to   = 0
        }
        model = jsonencode({
          refId         = "A"
          datasource    = { type = "prometheus", uid = var.prometheus_datasource_uid }
          expr          = lookup(rule.value, "absent", false) ? "absent_over_time(kube_deployment_spec_replicas{cluster=\"${rule.value.cluster}\",namespace=\"accounts\",deployment=~\"${rule.value.deployments}\"}[10m])" : "count by (deployment) (kube_deployment_spec_replicas{cluster=\"${rule.value.cluster}\",namespace=\"accounts\",deployment=~\"${rule.value.deployments}\"} > 0 and on (namespace, deployment) quantile_over_time(0.5, kube_deployment_status_replicas_available{cluster=\"${rule.value.cluster}\",namespace=\"accounts\",deployment=~\"${rule.value.deployments}\"}[10m]) == 0)"
          instant       = true
          intervalMs    = 1000
          maxDataPoints = 43200
        })
      }
      data {
        ref_id         = "B"
        datasource_uid = "__expr__"
        relative_time_range {
          from = 600
          to   = 0
        }
        model = jsonencode({
          refId      = "B"
          type       = "reduce"
          expression = "A"
          reducer    = "last"
          datasource = { type = "__expr__", uid = "__expr__" }
        })
      }
      data {
        ref_id         = "C"
        datasource_uid = "__expr__"
        relative_time_range {
          from = 600
          to   = 0
        }
        model = jsonencode({
          refId      = "C"
          type       = "threshold"
          expression = "B"
          datasource = { type = "__expr__", uid = "__expr__" }
          conditions = [{
            type      = "query"
            evaluator = { type = "gt", params = [0] }
            operator  = { type = "and" }
            query     = { params = ["C"] }
            reducer   = { type = "last", params = [] }
          }]
        })
      }
    }
  }
}

# Read only when the flag is on, so plans pass before the secret exists. The name stays under
# grafana-terraform* so the Atlantis task role can read it (see deadman.tf). The webhook URL WILL be
# written to Terraform state in plaintext, like the PagerDuty key (alerting.tf).
data "aws_secretsmanager_secret_version" "grafana_slack_webhook" {
  count     = var.accounts_stage_slack_enabled ? 1 : 0
  secret_id = "mzla/shared-services/grafana-terraform-slack-webhook"
}

resource "grafana_contact_point" "slack_accounts_stage" {
  count = var.accounts_stage_slack_enabled ? 1 : 0

  name               = "slack-accounts-stage"
  disable_provenance = true

  slack {
    url       = sensitive(jsondecode(data.aws_secretsmanager_secret_version.grafana_slack_webhook[0].secret_string)["url"])
    recipient = var.accounts_stage_slack_channel
    title     = "[{{ .Status | toUpper }}] {{ .CommonLabels.alertname }}"
    text      = "{{ range .Alerts }}{{ .Annotations.summary }}{{ if .Labels.deployment }} ({{ .Labels.deployment }}){{ end }}\n{{ end }}"
  }
}

# Always active: every day, all day. Mutes the Accounts tb-dev route, and tb-stage while Slack is
# off. Don't edit it in the UI or reuse it. Grafana's Alertmanager numbers sunday 0, so the range must
# start on sunday.
resource "grafana_mute_timing" "accounts_always" {
  name               = "accounts-mute-always"
  disable_provenance = true

  intervals {
    weekdays = ["sunday:saturday"]
  }
}
