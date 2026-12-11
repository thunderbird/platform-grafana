# Accounts (accounts.tb.pro) web tier on mzla-eks-tb-prod01 (platform-infrastructure#1936).
#
# Accounts exposes no app metrics yet, so these rules use kube-state-metrics and the ALB's
# CloudWatch metrics. All three page. Celery and Flower are covered by
# alerting-accounts-celery.tf and are excluded here.
#
# Before editing:
#   - The ALB and target group names come from the AWS Load Balancer Controller. They change only
#     if the accounts Ingress or Service is recreated. The healthy-hosts rule then reads no data and
#     pages, which is the signal to update the names below.
#   - CloudWatch publishes HTTPCode_Target_5XX_Count only for minutes that had a 5xx. With none in
#     the window the 5xx rule has no data, which is its healthy state, so it keeps no_data_state OK.
#     The healthy-hosts rule covers the ALB metrics going missing.
#   - Summaries carry no labels: the page route groups by alertname, and PagerDuty titles use
#     CommonAnnotations.summary, which is empty when two instances disagree.

locals {
  accounts_web_prod_sel = "cluster=\"mzla-eks-tb-prod01\",namespace=\"accounts\",deployment!~\"accounts-celery.*|accounts-flower\""

  accounts_alb_dimensions = {
    LoadBalancer = "app/k8s-accounts-accounts-cdc9240f74/cca181bd57dcda30"
    TargetGroup  = "targetgroup/k8s-accounts-accounts-1c46a97f6e/2910c4ffc222130d"
  }

  accounts_web_triage = "Check `kubectl -n accounts get pods,events` and `kubectl -n accounts logs --previous` for accounts-web on mzla-eks-tb-prod01. If Keycloak-customer alerts are firing too, start there."
}

resource "grafana_rule_group" "accounts_web_prod" {
  name               = "accounts-web-prod"
  folder_uid         = grafana_folder.accounts.uid
  interval_seconds   = 60
  disable_provenance = true

  rule {
    name           = "AccountsProdDeploymentUnavailable"
    condition      = "C"
    for            = "5m"
    no_data_state  = "Alerting"
    exec_err_state = "Error"
    labels = {
      severity = "page"
      cluster  = "mzla-eks-tb-prod01"
      service  = "accounts"
    }
    annotations = {
      summary     = "An Accounts Deployment on tb-prod has 0 available replicas"
      description = "{{ if $labels.deployment }}Deployment {{ $labels.deployment }} in namespace accounts on mzla-eks-tb-prod01 wants at least one replica but has had none available for 5 minutes. accounts.tb.pro is down.{{ else }}The query returned nothing: kube-state-metrics on tb-prod is not reaching VictoriaMetrics, so Accounts availability is unknown.{{ end }} ${local.accounts_web_triage} A deliberate scale to zero does not match."
      runbook_url = "https://github.com/thunderbird/platform-infrastructure/issues/1936"
    }

    # One series per Deployment that wants replicas, valued at its available count, so an empty
    # result means kube-state-metrics is gone rather than all healthy.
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
        expr          = "max by (deployment) (kube_deployment_status_replicas_available{${local.accounts_web_prod_sel}}) and on (deployment) (max by (deployment) (kube_deployment_spec_replicas{${local.accounts_web_prod_sel}}) > 0)"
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
          evaluator = { type = "lt", params = [1] }
          operator  = { type = "and" }
          query     = { params = ["C"] }
          reducer   = { type = "last", params = [] }
        }]
      })
    }
  }

  rule {
    name           = "AccountsProdAlbNoHealthyTargets"
    condition      = "C"
    for            = "5m"
    no_data_state  = "Alerting"
    exec_err_state = "Error"
    labels = {
      severity = "page"
      cluster  = "mzla-eks-tb-prod01"
      service  = "accounts"
    }
    annotations = {
      summary     = "The Accounts ALB on tb-prod has no healthy targets"
      description = "The accounts.tb.pro load balancer has had no healthy target for 5 minutes, so every request gets a 502 or 503. ${local.accounts_web_triage} If the pods are Ready, check the target group health checks in the tb-prod account (689951664252). No data here means the ALB or target group was replaced; update the names in alerting-accounts-web-prod.tf."
      runbook_url = "https://github.com/thunderbird/platform-infrastructure/issues/1936"
    }

    data {
      ref_id         = "A"
      datasource_uid = grafana_data_source.cloudwatch_tb_prod.uid
      relative_time_range {
        from = 600
        to   = 0
      }
      model = jsonencode({
        refId            = "A"
        datasource       = { type = "cloudwatch", uid = grafana_data_source.cloudwatch_tb_prod.uid }
        queryMode        = "Metrics"
        region           = "eu-central-1"
        namespace        = "AWS/ApplicationELB"
        metricName       = "HealthyHostCount"
        dimensions       = local.accounts_alb_dimensions
        statistic        = "Minimum"
        period           = "60"
        metricQueryType  = 0
        metricEditorMode = 0
        matchExact       = true
        id               = ""
        expression       = ""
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
          evaluator = { type = "lt", params = [1] }
          operator  = { type = "and" }
          query     = { params = ["C"] }
          reducer   = { type = "last", params = [] }
        }]
      })
    }
  }

  # Sums both counts over the same 10-minute window, so the sparse 5xx series cannot pair an old
  # bucket with a new one. At least 200 requests in the window; quiet hours have about 900.
  rule {
    name           = "AccountsProdAlbHigh5xxRate"
    condition      = "F"
    for            = "5m"
    no_data_state  = "OK"
    exec_err_state = "Error"
    labels = {
      severity = "page"
      cluster  = "mzla-eks-tb-prod01"
      service  = "accounts"
    }
    annotations = {
      summary     = "Accounts on tb-prod is answering more than 5% of requests with a 5xx"
      description = "accounts-web behind the accounts.tb.pro load balancer returned a 5xx for more than 5% of requests over 10 minutes, and has kept doing so for 5 minutes. ${local.accounts_web_triage} Also check the database and Redis, and whether a deploy just rolled out."
      runbook_url = "https://github.com/thunderbird/platform-infrastructure/issues/1936"
    }

    data {
      ref_id         = "A"
      datasource_uid = grafana_data_source.cloudwatch_tb_prod.uid
      relative_time_range {
        from = 600
        to   = 0
      }
      model = jsonencode({
        refId            = "A"
        datasource       = { type = "cloudwatch", uid = grafana_data_source.cloudwatch_tb_prod.uid }
        queryMode        = "Metrics"
        region           = "eu-central-1"
        namespace        = "AWS/ApplicationELB"
        metricName       = "HTTPCode_Target_5XX_Count"
        dimensions       = local.accounts_alb_dimensions
        statistic        = "Sum"
        period           = "60"
        metricQueryType  = 0
        metricEditorMode = 0
        matchExact       = true
        id               = ""
        expression       = ""
      })
    }
    data {
      ref_id         = "B"
      datasource_uid = grafana_data_source.cloudwatch_tb_prod.uid
      relative_time_range {
        from = 600
        to   = 0
      }
      model = jsonencode({
        refId            = "B"
        datasource       = { type = "cloudwatch", uid = grafana_data_source.cloudwatch_tb_prod.uid }
        queryMode        = "Metrics"
        region           = "eu-central-1"
        namespace        = "AWS/ApplicationELB"
        metricName       = "RequestCount"
        dimensions       = local.accounts_alb_dimensions
        statistic        = "Sum"
        period           = "60"
        metricQueryType  = 0
        metricEditorMode = 0
        matchExact       = true
        id               = ""
        expression       = ""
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
        type       = "reduce"
        expression = "A"
        reducer    = "sum"
        datasource = { type = "__expr__", uid = "__expr__" }
      })
    }
    data {
      ref_id         = "D"
      datasource_uid = "__expr__"
      relative_time_range {
        from = 600
        to   = 0
      }
      model = jsonencode({
        refId      = "D"
        type       = "reduce"
        expression = "B"
        reducer    = "sum"
        datasource = { type = "__expr__", uid = "__expr__" }
      })
    }
    data {
      ref_id         = "E"
      datasource_uid = "__expr__"
      relative_time_range {
        from = 600
        to   = 0
      }
      model = jsonencode({
        refId      = "E"
        type       = "math"
        expression = "($D >= 200) && ($C / $D > 0.05)"
        datasource = { type = "__expr__", uid = "__expr__" }
      })
    }
    data {
      ref_id         = "F"
      datasource_uid = "__expr__"
      relative_time_range {
        from = 600
        to   = 0
      }
      model = jsonencode({
        refId      = "F"
        type       = "threshold"
        expression = "E"
        datasource = { type = "__expr__", uid = "__expr__" }
        conditions = [{
          type      = "query"
          evaluator = { type = "gt", params = [0] }
          operator  = { type = "and" }
          query     = { params = ["F"] }
          reducer   = { type = "last", params = [] }
        }]
      })
    }
  }
}
