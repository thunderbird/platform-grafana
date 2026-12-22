# Stalwart management-port clients on mzla-eks-tb-dev01 (platform-infrastructure#1905). severity=warning: low-urgency PagerDuty, no page.

locals {
  thundermail_dev_cluster = "mzla-eks-tb-dev01"

  thundermail_dev_metric_rules = {
    ThundermailDevStalwartScrapeDown = {
      expr      = "sum(up{cluster=\"${local.thundermail_dev_cluster}\",namespace=\"thundermail\",job=\"stalwart-mgmt\"}) or vector(0)"
      threshold = 1
      lt        = true
      for       = "10m"
      no_data   = "Alerting"
      paused    = false
      summary   = "No Stalwart pod on tb-dev is being scraped"
      detail    = "No Stalwart metrics target on tb-dev has been up for 10 minutes. Stalwart is down, its metrics endpoint is off, vmagent is down, or vmagent has lost its pod security group (mzla-tb-dev-vmagent-pod). If up{cluster=\"mzla-eks-tb-dev01\",job=\"kube-state-metrics\"} is also missing, vmagent itself is the problem. Otherwise check that the vmagent pod's branch ENI carries that SG."
    }
    ThundermailDevMgmtClientWithoutPodEni = {
      expr      = "count by (namespace, pod) ((kube_pod_status_ready{cluster=\"${local.thundermail_dev_cluster}\",condition=\"true\",namespace=\"monitoring\",pod=~\"vmagent-.+\"} == 1 or kube_pod_status_ready{cluster=\"${local.thundermail_dev_cluster}\",condition=\"true\",namespace=\"tailscale\",pod=~\"ts-tb-dev-stalwart-thundermail-mgmt-.+\"} == 1) unless on (namespace, pod) kube_pod_container_resource_requests{cluster=\"${local.thundermail_dev_cluster}\",resource=\"vpc_amazonaws_com_pod_eni\"}) or count by (namespace) (absent(kube_pod_status_ready{cluster=\"${local.thundermail_dev_cluster}\",condition=\"true\",namespace=\"tailscale\",pod=~\"ts-tb-dev-stalwart-thundermail-mgmt-.+\"} == 1))"
      threshold = 0
      for       = "10m"
      no_data   = "OK"
      paused    = false
      summary   = "Stalwart mgmt client {{ $labels.namespace }}/{{ $labels.pod }} on tb-dev has no pod security group or is not Ready"
      detail    = "Either pod {{ $labels.namespace }}/{{ $labels.pod }} has been Ready for 10 minutes without a vpc.amazonaws.com/pod-eni request, so its SecurityGroupPolicy did not apply, or no Ready Tailscale stalwart-mgmt proxy pod exists (the alert then has no namespace or pod label). These pods need their pod security group to reach Stalwart's management port: without it vmagent stops scraping Stalwart, or tailnet admin access to stalwart-mgmt stops. Check the pod's labels against the SecurityGroupPolicy in its namespace (vmagent in monitoring, tailscale-stalwart-mgmt in tailscale) and that the vpc-resource webhook is healthy, then delete the pod so it is recreated with the policy."
    }
  }
}

resource "grafana_rule_group" "thundermail_dev" {
  name               = "thundermail-dev"
  folder_uid         = grafana_folder.thundermail.uid
  interval_seconds   = 60
  disable_provenance = true

  dynamic "rule" {
    for_each = local.thundermail_dev_metric_rules
    content {
      name           = rule.key
      condition      = "C"
      for            = rule.value.for
      is_paused      = rule.value.paused
      no_data_state  = rule.value.no_data
      exec_err_state = "Error"
      labels = {
        severity = "warning"
        cluster  = local.thundermail_dev_cluster
        service  = "thundermail"
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = "https://github.com/thunderbird/platform-infrastructure/issues/1905"
      }

      data {
        ref_id         = "A"
        datasource_uid = var.prometheus_datasource_uid
        relative_time_range {
          from = 900
          to   = 0
        }
        model = jsonencode({
          refId         = "A"
          datasource    = { type = "prometheus", uid = var.prometheus_datasource_uid }
          expr          = rule.value.expr
          instant       = true
          intervalMs    = 1000
          maxDataPoints = 43200
        })
      }
      data {
        ref_id         = "B"
        datasource_uid = "__expr__"
        relative_time_range {
          from = 900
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
          from = 900
          to   = 0
        }
        model = jsonencode({
          refId      = "C"
          type       = "threshold"
          expression = "B"
          datasource = { type = "__expr__", uid = "__expr__" }
          conditions = [{
            type      = "query"
            evaluator = { type = lookup(rule.value, "lt", false) ? "lt" : "gt", params = [rule.value.threshold] }
            operator  = { type = "and" }
            query     = { params = ["C"] }
            reducer   = { type = "last", params = [] }
          }]
        })
      }
    }
  }
}
