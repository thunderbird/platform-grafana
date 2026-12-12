resource "grafana_rule_group" "email_delivery_researcher" {
  name               = "email-delivery-researcher"
  folder_uid         = grafana_folder.core_services.uid
  interval_seconds   = 60
  disable_provenance = true

  rule {
    name           = "EmailDeliveryResearcherDown"
    condition      = "C"
    for            = "7m"
    no_data_state  = "OK"
    exec_err_state = "Error"
    labels = {
      severity = "warning"
      cluster  = "mzla-eks-workloads01"
      service  = "email-delivery-researcher"
    }
    annotations = {
      summary     = "email-delivery-researcher app or tunnel is mostly unavailable"
      description = "Deployment {{ $labels.deployment }} in namespace email-delivery-researcher on mzla-eks-workloads01 had no available replica for more than half of the last 10 minutes, for 7 minutes. If it is email-delivery-researcher, support agents get an error at https://email-delivery-researcher.pi.thunderbird.net; if it is email-delivery-researcher-tunnel, cloudflared is down and the host does not reach the app. A cloudflared that runs but has lost its Cloudflare connection does not fire this. Check kubectl -n email-delivery-researcher get pods,events and the email-delivery-researcher ArgoCD app. This rule only warns; ArgoCDApplicationDegraded can still page for the same app. Owner: platform (aatchison)."
      runbook_url = "https://github.com/thunderbird/platform-infrastructure/blob/main/docs/support-backend-services.md"
    }

    data {
      ref_id         = "A"
      datasource_uid = var.prometheus_datasource_uid
      relative_time_range {
        from = 600
        to   = 0
      }
      model = jsonencode({
        refId      = "A"
        datasource = { type = "prometheus", uid = var.prometheus_datasource_uid }
        expr       = "count by (deployment) ((kube_deployment_spec_replicas{cluster=\"mzla-eks-workloads01\", namespace=\"email-delivery-researcher\", job=\"kube-state-metrics\", source=\"\"} > 0) unless on (deployment) (avg_over_time((kube_deployment_status_replicas_available{cluster=\"mzla-eks-workloads01\", namespace=\"email-delivery-researcher\", job=\"kube-state-metrics\", source=\"\"} > bool 0)[10m:1m]) >= 0.5))"
        instant    = true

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

  rule {
    name           = "EmailDeliveryResearcherAbsent"
    condition      = "C"
    for            = "15m"
    no_data_state  = "OK"
    exec_err_state = "Error"
    labels = {
      severity = "warning"
      cluster  = "mzla-eks-workloads01"
      service  = "email-delivery-researcher"
    }
    annotations = {
      summary     = "email-delivery-researcher: kube-state-metrics series missing"
      description = "No kube_deployment_spec_replicas series for the email-delivery-researcher or email-delivery-researcher-tunnel Deployment on mzla-eks-workloads01 for 15 minutes, so EmailDeliveryResearcherDown cannot see it. Either the Deployment, Tunnel or namespace was pruned or deleted, or kube-state-metrics or the workloads01 VMAgent remote-write stopped. Check the email-delivery-researcher ArgoCD app and kube-state-metrics on workloads01. Owner: platform (aatchison)."
      runbook_url = "https://github.com/thunderbird/platform-infrastructure/blob/main/docs/support-backend-services.md"
    }

    data {
      ref_id         = "A"
      datasource_uid = var.prometheus_datasource_uid
      relative_time_range {
        from = 600
        to   = 0
      }
      model = jsonencode({
        refId      = "A"
        datasource = { type = "prometheus", uid = var.prometheus_datasource_uid }
        expr       = "absent(kube_deployment_spec_replicas{cluster=\"mzla-eks-workloads01\", namespace=\"email-delivery-researcher\", job=\"kube-state-metrics\", source=\"\", deployment=\"email-delivery-researcher\"}) or absent(kube_deployment_spec_replicas{cluster=\"mzla-eks-workloads01\", namespace=\"email-delivery-researcher\", job=\"kube-state-metrics\", source=\"\", deployment=\"email-delivery-researcher-tunnel\"})"
        instant    = true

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
