locals {
  accounts_prod_keycloak_logs = "cluster:=\"mzla-eks-tb-prod01\" namespace:=\"accounts\" ((\"keycloak-customer.keycloak-customer.svc\" (\"Max retries exceeded\" or ~\"5[0-9][0-9] Server Error\" or ~\"status: 5[0-9][0-9]\")) or (\"GET /health\" \"500 Internal Server Error\"))"
}

resource "grafana_rule_group" "accounts_prod_keycloak" {
  name               = "accounts-prod-keycloak"
  folder_uid         = grafana_folder.accounts.uid
  interval_seconds   = 60
  disable_provenance = true

  rule {
    name           = "AccountsProdKeycloakErrors"
    condition      = "C"
    for            = "3m"
    no_data_state  = "OK"
    exec_err_state = "KeepLast"
    labels = {
      severity = "warning"
      cluster  = "mzla-eks-tb-prod01"
      service  = "accounts"
    }
    annotations = {
      summary     = "Accounts on tb-prod keeps failing to reach Keycloak-customer"
      description = "Accounts on mzla-eks-tb-prod01 has logged more than 5 Keycloak-customer failure lines (connection refused, DNS failure or connect timeout, a 5xx on a sign-in call, or a /health readiness check answering 500) in every 5-minute window for 3 minutes ({{ printf \"%.0f\" $values.B.Value }} now). /health returns 500 only when Keycloak is unreachable, so accounts-web pods go unready and AccountsProdAlbNoHealthyTargets pages next. If the Keycloak-customer alerts are firing, start there. If Keycloak looks healthy, the path between them is broken: check the keycloak-customer SecurityGroupPolicy, CoreDNS, and a request from an accounts-web pod to http://keycloak-customer.keycloak-customer.svc.cluster.local/realms/tbpro. A Keycloak that accepts connections but never answers logs nothing here. Lines in Explore (VictoriaLogs): ${local.accounts_prod_keycloak_logs}"
      runbook_url = "https://github.com/thunderbird/platform-infrastructure/issues/1936"
    }

    data {
      ref_id         = "A"
      datasource_uid = local.victorialogs_ds_uid
      query_type     = "stats"
      relative_time_range {
        from = 300
        to   = 0
      }
      model = jsonencode({
        refId         = "A"
        datasource    = { type = "victoriametrics-logs-datasource", uid = local.victorialogs_ds_uid }
        editorMode    = "code"
        expr          = "_time:5m ${local.accounts_prod_keycloak_logs} | stats count() errors"
        queryType     = "stats"
        intervalMs    = 1000
        maxDataPoints = 43200
      })
    }
    data {
      ref_id         = "B"
      datasource_uid = "__expr__"
      relative_time_range {
        from = 300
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
        from = 300
        to   = 0
      }
      model = jsonencode({
        refId      = "C"
        type       = "threshold"
        expression = "B"
        datasource = { type = "__expr__", uid = "__expr__" }
        conditions = [{
          type      = "query"
          evaluator = { type = "gt", params = [5] }
          operator  = { type = "and" }
          query     = { params = ["C"] }
          reducer   = { type = "last", params = [] }
        }]
      })
    }
  }
}
