locals {
  keycloak_customer_signin_discovery_job = "keycloak-customer-oidc-discovery"
  keycloak_customer_signin_token_job     = "keycloak-customer-canary-token"
  keycloak_customer_signin_jobs          = "job=~\"${local.keycloak_customer_signin_discovery_job}|${local.keycloak_customer_signin_token_job}\""
  keycloak_customer_signin_rejected      = "probe_http_status_code{job=\"${local.keycloak_customer_signin_token_job}\"} >= 400 <= 401"

  keycloak_customer_signin_triage = "The probes run from blackbox-exporter on mzla-eks-shared01 against https://auth.tb.pro/realms/tbpro (platform-infrastructure argocd/observability/vmprobe-keycloak-customer-signin.yaml). Check KeycloakCustomerAllReplicasDown, KeycloakCustomerWorkloadUnavailable and KeycloakCustomerHigh5xxRate, then `kubectl -n keycloak-customer get pods,events` on mzla-eks-tb-prod01."

  keycloak_customer_signin_rules = {
    KeycloakCustomerSignInFailing = {
      severity = "page"
      expr     = "count by (job) (((max_over_time(probe_success{${local.keycloak_customer_signin_jobs}}[2m]) == 0) and on (job, instance) (count_over_time(probe_success{${local.keycloak_customer_signin_jobs}}[2m]) >= 2)) unless on (job, instance) ((count_eq_over_time(probe_http_status_code{job=\"${local.keycloak_customer_signin_token_job}\"}[2m], 400) + count_eq_over_time(probe_http_status_code{job=\"${local.keycloak_customer_signin_token_job}\"}[2m], 401)) > 0))"
      for      = "0s"
      summary  = "auth.tb.pro is failing its outside sign-in check"
      detail   = "An outside probe of auth.tb.pro has failed twice in a row: job keycloak-customer-oidc-discovery means the tbpro realm's OIDC discovery document is missing or wrong, and job keycloak-customer-canary-token means the token endpoint is not issuing tokens. The alert labels name the failing job. Sign-in to accounts.tb.pro and Thundermail is probably failing. If other outside probes from shared01 (cloudflare-access-gate, public-dns) fail at the same time, suspect shared01's outbound network instead. ${local.keycloak_customer_signin_triage}"
    }
    KeycloakCustomerCanaryRejected = {
      severity = "warning"
      expr     = "count by (job) (${local.keycloak_customer_signin_rejected})"
      for      = "15m"
      summary  = "The auth.tb.pro canary client is being rejected"
      detail   = "The token endpoint has answered the synthetic-canary client with HTTP 400 or 401 for 15 minutes, so KeycloakCustomerSignInFailing cannot see token failures. The client was deleted, disabled or had service accounts turned off in the tbpro realm, or its secret no longer matches mzla/shared-services/keycloak-customer-canary (us-east-1). Rotation steps: platform-infrastructure docs/observability.md, Keycloak-customer sign-in probe."
    }
    KeycloakCustomerSignInProbeAbsent = {
      severity = "warning"
      expr     = "absent(probe_success{job=\"${local.keycloak_customer_signin_discovery_job}\"}) or absent(probe_success{job=\"${local.keycloak_customer_signin_token_job}\"})"
      for      = "10m"
      summary  = "The auth.tb.pro sign-in probe has no data"
      detail   = "One of the auth.tb.pro probe jobs (named in the alert labels) has had no probe_success series for 10 minutes, so KeycloakCustomerSignInFailing cannot fire. Check blackbox-exporter and the VMProbe in namespace monitoring on mzla-eks-shared01, and the blackbox-exporter-config ExternalSecret."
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
