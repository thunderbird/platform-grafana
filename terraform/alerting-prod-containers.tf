locals {
  prod_container_group               = "prod-containers"
  prod_container_clusters            = ["mzla-eks-tb-prod01", "mzla-eks-workloads01"]
  prod_container_excluded_namespaces = ["aaq-scraper", "bamboohr-.+", "coding-agent", "default", "thundermail", ".+-(dev|stage|staging|rehearsal)"]

  prod_container_selector  = "cluster=~\"${join("|", local.prod_container_clusters)}\",namespace!~\"${join("|", local.prod_container_excluded_namespaces)}\""
  prod_container_by        = "max by (cluster, namespace, pod, container)"
  prod_container_restarts  = "${local.prod_container_by} (kube_pod_container_status_restarts_total{${local.prod_container_selector}})"
  prod_container_oom_last  = "(${local.prod_container_by} (kube_pod_container_status_last_terminated_reason{${local.prod_container_selector},reason=\"OOMKilled\"}) == 1)"
  prod_container_oom_ended = "((time() - ${local.prod_container_by} (kube_pod_container_status_last_terminated_timestamp{${local.prod_container_selector}})) < 3600)"
  prod_container_owner     = "kube_pod_owner{${local.prod_container_selector}"
  prod_container_workload  = "max by (cluster, namespace, pod, workload) (label_replace(${local.prod_container_owner},owner_kind=\"ReplicaSet\",owner_is_controller=\"true\"}, \"workload\", \"$1\", \"owner_name\", \"(.+)-[a-z0-9]+\") or label_replace(${local.prod_container_owner},owner_kind=\"Job\",owner_is_controller=\"true\"}, \"workload\", \"$1\", \"owner_name\", \"(.+?)(-[0-9]{8,})?\") or label_replace(${local.prod_container_owner},owner_kind!~\"ReplicaSet|Job||<none>\",owner_is_controller=\"true\"}, \"workload\", \"$1\", \"owner_name\", \"(.+)\") or label_replace(${local.prod_container_owner},owner_kind=~\"|<none>\"}, \"workload\", \"$1\", \"pod\", \"(.+)\"))"
  prod_container_join      = "* on (cluster, namespace, pod) group_left (workload) ${local.prod_container_workload}"
  prod_container_backoff   = "${local.prod_container_by} (max_over_time(kube_pod_container_status_waiting_reason{${local.prod_container_selector},reason=\"CrashLoopBackOff\"}[10m]))"
  prod_container_liveness = [for c in local.prod_container_clusters : join(" * ", [
    "(sum(up{cluster=\"${c}\",job=\"kube-state-metrics\"}) or vector(0))",
    "(count(label_match(${local.prod_container_restarts} ${local.prod_container_join}, \"cluster\", \"${c}\")) or vector(0))",
    "(count(container_memory_working_set_bytes{cluster=\"${c}\",container!=\"\",container!=\"POD\"}) or vector(0))",
  ])]

  prod_container_where       = "Pod {{ $labels.pod }} (container {{ $labels.container }}, workload {{ $labels.workload }}, namespace {{ $labels.namespace }}, cluster {{ $labels.cluster }})"
  prod_container_where_short = "{{ $labels.container }} in {{ $labels.namespace }}/{{ $labels.workload }} on {{ $labels.cluster }}"
  prod_container_kubectl     = "On {{ $labels.cluster }}: kubectl -n {{ $labels.namespace }} logs {{ $labels.pod }} -c {{ $labels.container }} --previous, and kubectl -n {{ $labels.namespace }} describe pod {{ $labels.pod }}."
  prod_container_dashboard   = "${var.grafana_url}/d/k8s-pod-container-resources?var-cluster={{ $labels.cluster }}&var-namespace={{ $labels.namespace }}&var-pod={{ $labels.pod }}&from=now-6h&to=now"
  prod_container_failed      = "A prod-containers alert rule returned an error or no data"

  # Appointment and Send never page (platform-infrastructure#1936): their page alerts go out as warnings.
  # So do Accounts and Keycloak-customer on tb-prod: one pod crashing or OOMKilled while another
  # serves is a warning there, and the replica and KubePodCrashLoopingUnavailableTbProd rules page
  # when none is left.
  prod_container_page_severity = "{{ if or (eq $labels.namespace \"appointment\") (eq $labels.namespace \"send\") (and (eq $labels.cluster \"mzla-eks-tb-prod01\") (or (eq $labels.namespace \"accounts\") (eq $labels.namespace \"keycloak-customer\"))) }}warning{{ else }}page{{ end }}"

  prod_container_rules = {
    KubeContainerOOMKilledProd = {
      severity = "page"
      expr     = "((increase((${local.prod_container_restarts})[1h:1m]) > 0) and ${local.prod_container_oom_ended} and ${local.prod_container_oom_last}) ${local.prod_container_join}"
      for      = "1m"
      no_data  = "OK"
      summary  = "${local.prod_container_where_short} was OOMKilled"
      detail   = "${local.prod_container_where} was killed for going over its memory limit. It restarted {{ printf \"%.0f\" $values.B.Value }} time(s) in the last hour; repeated OOM restarts are reported here, not by KubeContainerCrashLoopingProd. The alert clears an hour after the last kill, or when the pod is replaced. If it has stopped restarting and other replicas are healthy, this can wait for working hours; if it keeps restarting, raise the memory limit or roll back. ${local.prod_container_kubectl} Dashboard: ${local.prod_container_dashboard}"
    }
    KubeContainerCrashLoopingProd = {
      severity = "page"
      expr     = "((((increase((${local.prod_container_restarts})[30m:1m]) > 2) and (increase((${local.prod_container_restarts})[10m:1m]) > 0)) or ${local.prod_container_backoff}) unless ${local.prod_container_oom_last}) ${local.prod_container_join}"
      for      = "16m"
      no_data  = "OK"
      summary  = "${local.prod_container_where_short} is crash looping"
      detail   = "For the last 16 minutes, ${local.prod_container_where} has either restarted 3 or more times in 30 minutes (at least once in the last 10) or been in CrashLoopBackOff. OOM kills are reported by KubeContainerOOMKilledProd instead. ${local.prod_container_kubectl} Dashboard: ${local.prod_container_dashboard}"
    }
    KubeContainerMemoryNearLimitProd = {
      severity = "warning"
      expr     = "((${local.prod_container_by} (container_memory_working_set_bytes{${local.prod_container_selector},container!=\"\",container!=\"POD\"}) / ${local.prod_container_by} (kube_pod_container_resource_limits{${local.prod_container_selector},resource=\"memory\"})) > 0.9) ${local.prod_container_join}"
      for      = "10m"
      no_data  = "OK"
      summary  = "${local.prod_container_where_short} is above 90% of its memory limit"
      detail   = "${local.prod_container_where} has used more than 90% of its memory limit for 10 minutes ({{ humanizePercentage $values.B.Value }} now). It will be OOMKilled if it keeps growing. Warning only: low-urgency PagerDuty, posted to Slack. Dashboard: ${local.prod_container_dashboard}"
    }
    KubeContainerMetricsMissingProd = {
      severity = "warning"
      expr     = "(${join(" or ", [for i, c in local.prod_container_clusters : "label_set(${local.prod_container_liveness[i]}, \"cluster\", \"${c}\")"])}) < bool 1"
      for      = "10m"
      no_data  = "Alerting"
      summary  = "Container metrics for the prod container alerts are missing on {{ $labels.cluster }}"
      detail   = "For 10 minutes, {{ $labels.cluster }} has had no kube-state-metrics target up, no container restart series that join to a workload through kube_pod_owner, or no cAdvisor working-set series. KubeContainerOOMKilledProd, KubeContainerCrashLoopingProd and KubeContainerMemoryNearLimitProd cannot fire for that cluster until this clears. Check kube-state-metrics, the kubelet scrape in the cluster's vmagent, and whether vmagent is remote-writing. Warning only: low-urgency PagerDuty, posted to Slack."
    }
  }
}

resource "grafana_rule_group" "prod_containers" {
  name               = local.prod_container_group
  folder_uid         = grafana_folder.kubernetes.uid
  interval_seconds   = 60
  disable_provenance = true

  dynamic "rule" {
    for_each = local.prod_container_rules
    content {
      name           = rule.key
      condition      = "C"
      for            = rule.value.for
      no_data_state  = rule.value.no_data
      exec_err_state = "Error"
      labels = {
        severity    = rule.value.severity == "page" ? local.prod_container_page_severity : rule.value.severity
        service     = "kubernetes"
        alert_group = local.prod_container_group
      }
      annotations = {
        summary     = "{{ if $labels.cluster }}${rule.value.summary}{{ else }}${local.prod_container_failed}{{ end }}"
        description = "{{ if $labels.cluster }}${rule.value.detail}{{ else }}Grafana could not evaluate ${rule.key}: the query returned an error (sent as DatasourceError) or no data. Check the rule's state in Grafana and the VictoriaMetrics datasource.{{ end }}"
        runbook_url = "https://github.com/thunderbird/platform-infrastructure/blob/main/docs/observability.md#alerting--paging-pagerduty"
      }

      data {
        ref_id         = "A"
        datasource_uid = var.prometheus_datasource_uid
        relative_time_range {
          from = 3600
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
          from = 3600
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
          from = 3600
          to   = 0
        }
        model = jsonencode({
          refId      = "C"
          type       = "threshold"
          expression = "B"
          datasource = { type = "__expr__", uid = "__expr__" }
          conditions = [{
            evaluator = { type = "gt", params = [0] }
          }]
        })
      }
    }
  }
}
