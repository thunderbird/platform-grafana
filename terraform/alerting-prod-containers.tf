locals {
  prod_container_selector    = "cluster=~\"mzla-eks-tb-prod01|mzla-eks-workloads01\",namespace!~\"aaq-scraper|.+-dev\""
  prod_container_by          = "max by (cluster, namespace, pod, container)"
  prod_container_on          = "on (cluster, namespace, pod, container)"
  prod_container_oom_last    = "(${local.prod_container_by} (kube_pod_container_status_last_terminated_reason{${local.prod_container_selector},reason=\"OOMKilled\"}) == 1)"
  prod_container_where       = "Pod {{ $labels.pod }} (container {{ $labels.container }}, namespace {{ $labels.namespace }}, cluster {{ $labels.cluster }})"
  prod_container_where_short = "{{ $labels.container }} in {{ $labels.namespace }} on {{ $labels.cluster }}"
  prod_container_dashboard   = "${var.grafana_url}/d/k8s-pod-container-resources?var-cluster={{ $labels.cluster }}&var-namespace={{ $labels.namespace }}&var-pod={{ $labels.pod }}"

  prod_container_rules = {
    KubeContainerOOMKilledProd = {
      severity  = "page"
      expr      = "(${local.prod_container_by} (increase(kube_pod_container_status_restarts_total{${local.prod_container_selector}}[30m])) > 0) and ${local.prod_container_on} ${local.prod_container_oom_last}"
      threshold = 0
      for       = "0s"
      window    = 1800
      summary   = "${local.prod_container_where_short} was OOMKilled"
      detail    = "${local.prod_container_where} was killed for going over its memory limit and restarted in the last 30 minutes. Work in flight in that container was lost, and a queue worker's backlog grows while it restarts. The alert clears 30 minutes after the last OOM kill. Look at the memory trend for a leak or a spike, then fix the leak or raise the limit. Dashboard: ${local.prod_container_dashboard}"
    }
    KubeContainerCrashLoopingProd = {
      severity  = "page"
      expr      = "((${local.prod_container_by} (increase(kube_pod_container_status_restarts_total{${local.prod_container_selector}}[30m])) > 2) or ${local.prod_container_on} (${local.prod_container_by} (max_over_time(kube_pod_container_status_waiting_reason{${local.prod_container_selector},reason=\"CrashLoopBackOff\"}[10m])))) unless ${local.prod_container_on} ${local.prod_container_oom_last}"
      threshold = 0
      for       = "15m"
      window    = 1800
      summary   = "${local.prod_container_where_short} is crash looping"
      detail    = "${local.prod_container_where} has restarted 3 or more times in 30 minutes, or kept going back into CrashLoopBackOff, for the last 15 minutes. Restarts caused by OOM kills are reported by KubeContainerOOMKilledProd instead. Check the previous container's logs (kubectl logs --previous) and the pod's events. Dashboard: ${local.prod_container_dashboard}"
    }
    KubeContainerMemoryNearLimitProd = {
      severity  = "warning"
      expr      = "${local.prod_container_by} (container_memory_working_set_bytes{${local.prod_container_selector},container!=\"\",container!=\"POD\"}) / ${local.prod_container_on} ${local.prod_container_by} (kube_pod_container_resource_limits{${local.prod_container_selector},resource=\"memory\"})"
      threshold = 0.9
      for       = "10m"
      window    = 900
      summary   = "${local.prod_container_where_short} is above 90% of its memory limit"
      detail    = "${local.prod_container_where} has used more than 90% of its memory limit for 10 minutes ({{ humanizePercentage $values.B.Value }} now). It will be OOMKilled if it keeps growing. Warning only: low-urgency PagerDuty, posted to Slack. Dashboard: ${local.prod_container_dashboard}"
    }
  }
}

resource "grafana_rule_group" "prod_containers" {
  name               = "prod-containers"
  folder_uid         = grafana_folder.kubernetes.uid
  interval_seconds   = 60
  disable_provenance = true

  dynamic "rule" {
    for_each = local.prod_container_rules
    content {
      name           = rule.key
      condition      = "C"
      for            = rule.value.for
      no_data_state  = "OK"
      exec_err_state = "Error"
      labels = {
        severity = rule.value.severity
        service  = "kubernetes"
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = "https://github.com/thunderbird/platform-infrastructure/blob/main/docs/observability.md#alerting--paging-pagerduty"
      }

      data {
        ref_id         = "A"
        datasource_uid = var.prometheus_datasource_uid
        relative_time_range {
          from = rule.value.window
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
          from = rule.value.window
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
          from = rule.value.window
          to   = 0
        }
        model = jsonencode({
          refId      = "C"
          type       = "threshold"
          expression = "B"
          datasource = { type = "__expr__", uid = "__expr__" }
          conditions = [{
            type      = "query"
            evaluator = { type = "gt", params = [rule.value.threshold] }
            operator  = { type = "and" }
            query     = { params = ["C"] }
            reducer   = { type = "last", params = [] }
          }]
        })
      }
    }
  }
}
