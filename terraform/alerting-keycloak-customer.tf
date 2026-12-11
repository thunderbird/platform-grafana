# Keycloak-customer (auth.tb.pro) on mzla-eks-tb-prod01 (platform-infrastructure#1936).
#
# Accounts and Thundermail sign in through this Keycloak, so an outage here is an outage of both.
# All three rules page. The first two copy the shared01 KeycloakAllReplicasDown and
# KeycloakHigh5xxRate rules; the third reads kube-state-metrics, so it still fires when the
# metrics scrape is fine but the pods are not Ready.
#
# Every query returns a value when healthy, so no_data_state Alerting only fires when the series
# are gone. Summaries carry no labels: the page route groups by alertname, and PagerDuty titles use
# CommonAnnotations.summary, which is empty when two instances disagree.

locals {
  keycloak_customer_sel  = "cluster=\"mzla-eks-tb-prod01\",namespace=\"keycloak-customer\""
  keycloak_customer_job  = "${local.keycloak_customer_sel},job=\"keycloak-customer-metrics\""
  keycloak_customer_reqs = "sum(rate(http_server_requests_seconds_count{${local.keycloak_customer_job}}[5m]))"

  # One series per StatefulSet or Deployment: available replicas, plus 1 when it is scaled to zero
  # on purpose.
  keycloak_customer_workloads = join(" or ", [
    for kind, m in {
      statefulset = { available = "kube_statefulset_status_replicas_available", spec = "kube_statefulset_replicas" }
      deployment  = { available = "kube_deployment_status_replicas_available", spec = "kube_deployment_spec_replicas" }
    } :
    "(max by (workload) (label_replace(${m.available}{${local.keycloak_customer_sel}}, \"workload\", \"$1\", \"${kind}\", \"(.+)\")) + on (workload) (max by (workload) (label_replace(${m.spec}{${local.keycloak_customer_sel}}, \"workload\", \"$1\", \"${kind}\", \"(.+)\")) == bool 0))"
  ])

  keycloak_customer_triage = "Check `kubectl -n keycloak-customer get pods,events` and the pod logs on mzla-eks-tb-prod01, then the database connection (shared Neon) in the startup log. Sign-in to accounts.tb.pro and Thundermail fails while this fires."

  keycloak_customer_rules = {
    KeycloakCustomerAllReplicasDown = {
      expr      = "sum(up{${local.keycloak_customer_job}} == 1) or vector(0)"
      threshold = 1
      lt        = true
      for       = "2m"
      summary   = "All Keycloak-customer replicas on tb-prod are down"
      detail    = "No Keycloak-customer metrics target in namespace keycloak-customer on mzla-eks-tb-prod01 has been up for 2 minutes, so auth.tb.pro is probably not signing anyone in. If KeycloakCustomerWorkloadUnavailable is not firing, the pods are Ready and only the scrape is failing; if ThundermailProdStalwartScrapeDown fires too, suspect vmagent in namespace monitoring on tb-prod. ${local.keycloak_customer_triage}"
    }
    KeycloakCustomerHigh5xxRate = {
      # Below 0.5 req/s the ratio is too noisy to page on; the rule then reads 0.
      expr      = "((sum(rate(http_server_requests_seconds_count{${local.keycloak_customer_job},status=~\"5..\"}[5m])) / ${local.keycloak_customer_reqs}) and on () (${local.keycloak_customer_reqs} > 0.5)) or vector(0)"
      threshold = 0.05
      lt        = false
      for       = "10m"
      summary   = "Keycloak-customer on tb-prod is answering more than 5% of requests with a 5xx"
      detail    = "More than 5% of requests to Keycloak-customer on mzla-eks-tb-prod01 have returned a 5xx for 10 minutes ({{ humanizePercentage $values.B.Value }} now), while the pods are up. Usually the database, the Infinispan cache or memory. ${local.keycloak_customer_triage}"
    }
    KeycloakCustomerWorkloadUnavailable = {
      expr      = local.keycloak_customer_workloads
      threshold = 1
      lt        = true
      for       = "5m"
      summary   = "{{ if $labels.workload }}A Keycloak-customer workload on tb-prod has 0 available replicas{{ else }}Keycloak-customer availability on tb-prod is unknown: no kube-state-metrics data{{ end }}"
      detail    = "{{ if $labels.workload }}{{ $labels.workload }} in namespace keycloak-customer on mzla-eks-tb-prod01 wants at least one replica but has had none available for 5 minutes. ${local.keycloak_customer_triage}{{ else }}The query returned nothing or failed, so Keycloak-customer availability is unknown. Check kube-state-metrics and vmagent in namespace monitoring on tb-prod.{{ end }}"
    }
  }
}

resource "grafana_rule_group" "keycloak_customer_prod" {
  name               = "keycloak-customer-prod"
  folder_uid         = grafana_folder.keycloak.uid
  interval_seconds   = 60
  disable_provenance = true

  dynamic "rule" {
    for_each = local.keycloak_customer_rules
    content {
      name           = rule.key
      condition      = "C"
      for            = rule.value.for
      no_data_state  = "Alerting"
      exec_err_state = "Error"
      labels = {
        severity = "page"
        cluster  = "mzla-eks-tb-prod01"
        service  = "keycloak-customer"
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = "https://github.com/thunderbird/platform-infrastructure/issues/1936"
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
            evaluator = { type = rule.value.lt ? "lt" : "gt", params = [rule.value.threshold] }
            operator  = { type = "and" }
            query     = { params = ["C"] }
            reducer   = { type = "last", params = [] }
          }]
        })
      }
    }
  }
}
