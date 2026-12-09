# Accounts Celery workers and Flower on tb-dev, tb-stage and tb-prod (namespace accounts).
#
# Flower's own /metrics is not scraped on these clusters, so these rules use kube-state-metrics
# Deployment availability. Celery matches accounts-celery.* so a later split into per-queue
# Deployments stays covered. Routing is by severity in alerting.tf: prod Celery pages; everything
# else is warning (low-urgency PagerDuty -> Slack #mzla-pages, no page). Flower is only the
# monitoring UI, so it never pages.

locals {
  accounts_celery_envs = {
    Dev   = { cluster = "mzla-eks-tb-dev01", env = "tb-dev", celery_severity = "warning", celery_for = "15m" }
    Stage = { cluster = "mzla-eks-tb-stage01", env = "tb-stage", celery_severity = "warning", celery_for = "15m" }
    Prod  = { cluster = "mzla-eks-tb-prod01", env = "tb-prod", celery_severity = "critical", celery_for = "5m" }
  }

  accounts_celery_rules = merge([
    for suffix, e in local.accounts_celery_envs : {
      "AccountsCeleryUnavailable${suffix}" = {
        cluster     = e.cluster
        component   = "celery"
        deployments = "accounts-celery.*"
        severity    = e.celery_severity
        for         = e.celery_for
        summary     = "accounts/{{ $labels.deployment }} on ${e.env} has 0 available replicas"
        detail      = "Celery Deployment {{ $labels.deployment }} in namespace accounts on ${e.cluster} wants at least one replica but has had none available for ${e.celery_for}. Background tasks, including Paddle webhooks and mailbox activation, are not being processed. Check pod events and container logs; a deliberate scale to zero does not match."
      }
      "AccountsFlowerUnavailable${suffix}" = {
        cluster     = e.cluster
        component   = "flower"
        deployments = "accounts-flower"
        severity    = "warning"
        for         = "15m"
        summary     = "accounts/accounts-flower on ${e.env} has 0 available replicas"
        detail      = "The Flower Deployment in namespace accounts on ${e.cluster} wants at least one replica but has had none available for 15m. Celery itself is covered by AccountsCeleryUnavailable${suffix}; this only means the Flower UI is down. Check pod events and container logs."
      }
    }
  ]...)
}

resource "grafana_rule_group" "accounts_celery_flower" {
  name               = "accounts-celery-flower"
  folder_uid         = grafana_folder.accounts.uid
  interval_seconds   = 60
  disable_provenance = true

  dynamic "rule" {
    for_each = local.accounts_celery_rules
    content {
      name           = rule.key
      condition      = "C"
      for            = rule.value.for
      no_data_state  = "OK"
      exec_err_state = "Error"
      labels = {
        severity  = rule.value.severity
        cluster   = rule.value.cluster
        service   = "accounts"
        component = rule.value.component
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = "https://github.com/thunderbird/platform-infrastructure/issues/1945"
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
          expr          = "count by (deployment) (kube_deployment_spec_replicas{cluster=\"${rule.value.cluster}\",namespace=\"accounts\",deployment=~\"${rule.value.deployments}\"} > 0 and on (namespace, deployment) kube_deployment_status_replicas_available{cluster=\"${rule.value.cluster}\",namespace=\"accounts\",deployment=~\"${rule.value.deployments}\"} == 0)"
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
