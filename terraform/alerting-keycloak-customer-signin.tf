locals {
  keycloak_customer_signin_discovery_job = "keycloak-customer-oidc-discovery"
  keycloak_customer_signin_token_job     = "keycloak-customer-oauth2"
  keycloak_customer_signin_jobs          = "job=~\"${local.keycloak_customer_signin_discovery_job}|${local.keycloak_customer_signin_token_job}\""

  keycloak_customer_signin_triage = "The probes run from blackbox-exporter on mzla-eks-shared01 against https://auth.tb.pro/realms/tbpro (platform-infrastructure argocd/observability/vmprobe-keycloak-customer-signin.yaml). Check KeycloakCustomerAllReplicasDown, KeycloakCustomerWorkloadUnavailable and KeycloakCustomerHigh5xxRate, then `kubectl -n keycloak-customer get pods,events` on mzla-eks-tb-prod01."

  keycloak_customer_signin_rules = {
    KeycloakCustomerSignInFailing = {
      severity = "page"
      expr     = "count by (job) ((max_over_time(probe_success{${local.keycloak_customer_signin_jobs}}[2m]) == 0) and on (job, instance) (count_over_time(probe_success{${local.keycloak_customer_signin_jobs}}[2m]) >= 2))"
      for      = "0s"
      summary  = "auth.tb.pro is failing its outside sign-in check"
      detail   = "An outside probe of auth.tb.pro has failed twice in a row: job keycloak-customer-oidc-discovery means the tbpro realm's OIDC discovery document is missing or wrong, and job keycloak-customer-oauth2 failing on its own means Keycloak did not issue a token to the synthetic-canary client. The alert labels name the failing job. For the oauth2 job, `kubectl -n monitoring logs deploy/blackbox-exporter | grep oauth2` on mzla-eks-shared01 shows the reason: invalid_client means the canary client or its secret (mzla/shared-services/keycloak-customer-canary) is broken, not that sign-in is down. Otherwise sign-in to accounts.tb.pro and Thundermail is probably failing. If other outside probes from shared01 (cloudflare-access-gate, public-dns) fail at the same time, suspect shared01's outbound network instead. ${local.keycloak_customer_signin_triage}"
    }
    KeycloakCustomerSignInProbeAbsent = {
      severity = "warning"
      expr     = "absent(probe_success{job=\"${local.keycloak_customer_signin_discovery_job}\"}) or absent(probe_success{job=\"${local.keycloak_customer_signin_token_job}\"})"
      for      = "10m"
      summary  = "The auth.tb.pro sign-in probe has no data"
      detail   = "One of the auth.tb.pro probe jobs (named in the alert labels) has had no probe_success series for 10 minutes, so KeycloakCustomerSignInFailing cannot fire. Check blackbox-exporter and the keycloak-customer-oidc-discovery and keycloak-customer-oauth2 VMProbes in namespace monitoring on mzla-eks-shared01, and the blackbox-exporter-config ExternalSecret."
    }
  }
}

resource "grafana_rule_group" "keycloak_customer_signin" {
  name               = "keycloak-customer-signin"
  folder_uid         = grafana_folder.keycloak.uid
  interval_seconds   = 60
  disable_provenance = true

  dynamic "rule" {
    for_each = local.keycloak_customer_signin_rules
    content {
      name           = rule.key
      condition      = "C"
      for            = rule.value.for
      is_paused      = true
      no_data_state  = "OK"
      exec_err_state = "KeepLast"
      labels = {
        severity = rule.value.severity
        cluster  = "mzla-eks-tb-prod01"
        service  = "keycloak-customer"
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = "https://github.com/thunderbird/platform-infrastructure/blob/main/docs/observability.md#synthetic-probes-blackbox-exporter"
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
