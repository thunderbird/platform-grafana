locals {
  tb_prod_pg_sel = "cluster:=\"mzla-eks-tb-prod01\""

  tb_prod_pg_conn_limit = "(i(\"too many connections\") or \"remaining connection slots\" or \"too many clients\" or \"no more connections allowed\" or \"query_wait_timeout\" or \"rate limit exceeded\")"

  tb_prod_pg_shared_hint = "If Postgres alerts for other tb-prod services fire too, suspect Neon or the PrivateLink endpoints rather than the app. The runbook lists each service's Neon endpoint."

  tb_prod_pg_groups = {
    thundermail = {
      folder_uid = grafana_folder.thundermail.uid
      rules = {
        ThundermailProdPostgresErrors = {
          severity  = "page"
          logs      = true
          exec_err  = "Error"
          expr      = "_time:5m ${local.tb_prod_pg_sel} namespace:=\"thundermail\" container:=\"stalwart\" (\"store.postgresql-error\" or \"store.pool-error\") -~\"code = \\\"(22|23|40|42|54)\" | stats count() errors"
          window    = 300
          threshold = 10
          for       = "10m"
          summary   = "Stalwart on tb-prod keeps failing to reach its Neon Postgres"
          detail    = "Stalwart on mzla-eks-tb-prod01 has logged more than 10 PostgreSQL connection or pool errors in every 5-minute window for 10 minutes ({{ printf \"%.0f\" $values.B.Value }} now). SQL errors caused by bad data are not counted, so IMAP, JMAP and delivery are probably failing. In Explore (VictoriaLogs), search container stalwart in namespace thundermail for store.postgresql-error and store.pool-error to read the reason, then check the Thundermail Neon project in the Neon console. ${local.tb_prod_pg_shared_hint}"
        }
        ThundermailProdPostgresConnectionLimit = {
          severity  = "warning"
          logs      = true
          expr      = "_time:15m ${local.tb_prod_pg_sel} namespace:=\"thundermail\" container:=\"stalwart\" (\"store.postgresql-error\" or \"store.pool-error\") ${local.tb_prod_pg_conn_limit} | stats count() errors"
          window    = 900
          threshold = 0
          for       = "0s"
          summary   = "Stalwart on tb-prod hit a Neon connection limit"
          detail    = "Stalwart on mzla-eks-tb-prod01 logged {{ printf \"%.0f\" $values.B.Value }} PostgreSQL errors in the last 15 minutes where Neon refused a new connection. Each Stalwart pod is configured for up to 10 connections (poolMaxConnections). Check connection counts for the Thundermail Neon project in the Neon console and whether something else is holding connections."
        }
      }
    }

    keycloak-customer = {
      folder_uid = grafana_folder.keycloak.uid
      rules = {
        KeycloakCustomerPostgresErrors = {
          severity  = "warning"
          logs      = true
          expr      = "_time:5m ${local.tb_prod_pg_sel} namespace:=\"keycloak-customer\" (\"This connection has been closed\" or \"An I/O error occurred\" or \"connection attempt failed\" or \"Check that the hostname and port are correct\" or \"Acquisition timeout while waiting for new connection\" or \"Unable to acquire JDBC Connection\" or \"JDBCConnectionException\" or \"Couldn't connect to compute node\" or \"password authentication failed\") -\"\\tat \" | stats count() errors"
          window    = 300
          threshold = 5
          for       = "10m"
          summary   = "Keycloak-customer on tb-prod keeps failing to reach its Neon Postgres"
          detail    = "Keycloak-customer on mzla-eks-tb-prod01 has logged more than 5 database connection errors in every 5-minute window for 10 minutes ({{ printf \"%.0f\" $values.B.Value }} now). If sign-in is failing, the Keycloak-customer availability or 5xx pages fire as well. Read the PSQLException and io.agroal.pool lines in `kubectl -n keycloak-customer logs`, then check the Keycloak Neon project in the Neon console; the legacy ECS Keycloak shares that database. ${local.tb_prod_pg_shared_hint}"
        }
        KeycloakCustomerDbPoolWaiting = {
          severity  = "warning"
          expr      = "max(agroal_awaiting_count{cluster=\"mzla-eks-tb-prod01\",namespace=\"keycloak-customer\",job=\"keycloak-customer-metrics\"}) or vector(0)"
          threshold = 0
          for       = "5m"
          summary   = "Keycloak-customer on tb-prod has requests waiting for a database connection"
          detail    = "Requests on a Keycloak-customer pod on mzla-eks-tb-prod01 have been queued for a pooled database connection at every check for 5 minutes ({{ printf \"%.0f\" $values.B.Value }} waiting now). Normally nothing waits. Either the pool is exhausted or new connections to Neon are slow to open; compare agroal_active_count with the pool size and check the Neon compute."
        }
        KeycloakCustomerPostgresConnectionLimit = {
          severity  = "warning"
          logs      = true
          expr      = "_time:15m ${local.tb_prod_pg_sel} namespace:=\"keycloak-customer\" (${local.tb_prod_pg_conn_limit} or i(\"sorry, acquisition timeout\")) -\"\\tat \" | stats count() errors"
          window    = 900
          threshold = 0
          for       = "0s"
          summary   = "Keycloak-customer on tb-prod hit a database connection limit"
          detail    = "Keycloak-customer on mzla-eks-tb-prod01 logged {{ printf \"%.0f\" $values.B.Value }} lines in the last 15 minutes where Neon or PgBouncer refused a connection, or the Agroal pool was full. The Keycloak database is shared with the legacy ECS Keycloak, so check both for connection use in the Neon console."
        }
      }
    }

    accounts = {
      folder_uid = grafana_folder.accounts.uid
      rules = {
        AccountsProdPostgresErrors = {
          severity  = "warning"
          logs      = true
          expr      = "_time:5m ${local.tb_prod_pg_sel} namespace:=\"accounts\" container:=\"accounts\" (\"OperationalError\" or \"InterfaceError\") -\"kombu\" | stats count() errors"
          window    = 300
          threshold = 5
          for       = "10m"
          summary   = "accounts-web on tb-prod keeps logging database errors"
          detail    = "accounts-web on mzla-eks-tb-prod01 has logged more than 5 OperationalError or InterfaceError lines in every 5-minute window for 10 minutes ({{ printf \"%.0f\" $values.B.Value }} now); one failed request logs 2 or 3. The pods stay Ready because /health does not check the database, so if users are affected AccountsProdAlbHigh5xxRate pages too. Statement timeouts and deadlocks also count. Read the lines in `kubectl -n accounts logs deploy/accounts-web`, then check the Accounts Neon project in the Neon console. ${local.tb_prod_pg_shared_hint}"
        }
        AccountsProdPostgresConnectionLimit = {
          severity  = "warning"
          logs      = true
          expr      = "_time:15m ${local.tb_prod_pg_sel} namespace:=\"accounts\" ${local.tb_prod_pg_conn_limit} | stats count() errors"
          window    = 900
          threshold = 0
          for       = "0s"
          summary   = "Accounts on tb-prod hit a Neon connection limit"
          detail    = "Accounts on mzla-eks-tb-prod01 logged {{ printf \"%.0f\" $values.B.Value }} lines in the last 15 minutes where Neon or its PgBouncer refused a connection. Check connection use for the Accounts Neon project in the Neon console and the Celery worker count."
        }
      }
    }
  }
}

resource "grafana_rule_group" "tb_prod_postgres" {
  for_each = local.tb_prod_pg_groups

  name               = "${each.key}-prod-postgres"
  folder_uid         = each.value.folder_uid
  interval_seconds   = 60
  disable_provenance = true

  dynamic "rule" {
    for_each = each.value.rules
    content {
      name           = rule.key
      condition      = "C"
      for            = rule.value.for
      no_data_state  = "OK"
      exec_err_state = lookup(rule.value, "exec_err", lookup(rule.value, "logs", false) ? "KeepLast" : "Error")
      labels = {
        severity = rule.value.severity
        cluster  = "mzla-eks-tb-prod01"
        service  = each.key
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = rule.value.severity == "page" ? "${local.tb_prod_runbook}#${lower(rule.key)}" : "https://github.com/thunderbird/platform-infrastructure/issues/1988"
      }

      data {
        ref_id         = "A"
        datasource_uid = lookup(rule.value, "logs", false) ? local.victorialogs_ds_uid : var.prometheus_datasource_uid
        query_type     = lookup(rule.value, "logs", false) ? "stats" : null
        relative_time_range {
          from = lookup(rule.value, "window", 600)
          to   = 0
        }
        model = lookup(rule.value, "logs", false) ? jsonencode({
          refId         = "A"
          datasource    = { type = "victoriametrics-logs-datasource", uid = local.victorialogs_ds_uid }
          editorMode    = "code"
          expr          = rule.value.expr
          queryType     = "stats"
          intervalMs    = 1000
          maxDataPoints = 43200
          }) : jsonencode({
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
          from = lookup(rule.value, "window", 600)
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
          from = lookup(rule.value, "window", 600)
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
