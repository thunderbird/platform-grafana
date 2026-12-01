resource "grafana_folder" "accounts" {
  title = "Accounts"
}

locals {
  accounts_celery_prod_logs = "cluster:\"mzla-eks-tb-prod01\" namespace:\"accounts\" container:accounts-celery*"
  accounts_celery_runbook   = "https://github.com/thunderbird/thunderbird-accounts/blob/main/docs/tasks.rst#queue-monitoring"
  accounts_celery_dashboard = "${var.grafana_url}/d/accounts-celery-flower"

  accounts_celery_report_window  = 900
  accounts_celery_report_armed   = 259200
  accounts_celery_wait_window    = 300
  accounts_celery_wait_p50_limit = 30
  accounts_celery_backlog_window = 600
  accounts_celery_backlog_limits = { celery = 50, low = 200 }

  accounts_celery_prod_rules = {
    AccountsCeleryQueueReportMissingProd = {
      severity = "page"
      window   = local.accounts_celery_report_armed
      expr     = "_time:${local.accounts_celery_report_armed}s ${local.accounts_celery_prod_logs} \"[celery-queue-depth]\" | stats count() if (_time:${local.accounts_celery_report_window}s) recent, count() total | filter total:>0 recent:0 | stats count() missing"
      limit    = 0
      for      = "0s"
      summary  = "Accounts Celery on tb-prod has not reported queue depths for 15 minutes"
      detail   = "No [celery-queue-depth] line from accounts-celery on mzla-eks-tb-prod01 in the last 15 minutes, after at least one in the last 3 days. The report is a beat task on the critical queue that expires after 60 s, so it stops when beat is down, when no worker takes critical tasks within a minute, or when Redis is down. Paddle webhooks and mail activation are on that queue. Check the accounts-celery pods (kubectl -n accounts get pods -l app.kubernetes.io/name=accounts), their logs for 'Discarding revoked task: thunderbird_accounts.celery.tasks.report_queue_depths', and Redis. If accounts-celery logs nothing at all, check log shipping to VictoriaLogs first. If thunderbird-accounts was rolled back to an image without the report, silence this rule for 3 days. Dashboard: ${local.accounts_celery_dashboard}"
    }
    AccountsCeleryCriticalQueueWaitProd = {
      severity = "page"
      window   = local.accounts_celery_wait_window
      expr     = "_time:${local.accounts_celery_wait_window}s ${local.accounts_celery_prod_logs} \"[celery-queue-wait]\" | extract \"queue=<queue> wait_seconds=<wait>\" | filter queue:=critical | stats quantile(0.5, wait) wait_p50 | filter wait_p50:>=0"
      limit    = local.accounts_celery_wait_p50_limit
      for      = "5m"
      summary  = "Accounts Celery critical queue: median wait over 30 s for 5 minutes on tb-prod"
      detail   = "For 5 minutes, half or more of the tasks started on the Accounts critical Celery queue in each 5-minute window waited over ${local.accounts_celery_wait_p50_limit} s ({{ printf \"%.0f\" $values.B.Value }} s now). Paddle webhooks, Stalwart account creation and mail access grants are delayed, so new subscribers wait for their mailbox. Check that critical workers are up and not saturated: kubectl -n accounts get pods -l app.kubernetes.io/name=accounts, and the [celery-queue-depth] queue=critical lines. Scale the worker that consumes critical, or stop whatever is holding its processes. Dashboard: ${local.accounts_celery_dashboard}"
    }
    AccountsCeleryQueueBacklogProd = {
      severity = "warning"
      window   = local.accounts_celery_backlog_window
      expr     = "_time:${local.accounts_celery_backlog_window}s ${local.accounts_celery_prod_logs} \"[celery-queue-depth]\" | extract \"queue=<queue> depth=<depth>\" | filter queue:in(${join(", ", keys(local.accounts_celery_backlog_limits))}) | stats by (queue) min(depth) depth | filter ${join(" or ", [for q, limit in local.accounts_celery_backlog_limits : "(queue:=${q} depth:>${limit})"])}"
      limit    = 0
      for      = "0s"
      summary  = "Accounts Celery has a sustained queue backlog on tb-prod"
      detail   = "The Accounts Celery {{ $labels.queue }} queue on mzla-eks-tb-prod01 has held at least {{ printf \"%.0f\" $values.B.Value }} waiting tasks in every depth report for 10 minutes (limits: celery ${local.accounts_celery_backlog_limits.celery}, low ${local.accounts_celery_backlog_limits.low}). Telemetry (low) or background work (celery) is falling behind; Paddle and activation tasks are on critical and page separately. Check worker capacity for that queue and for slow tasks in the worker logs. Warning only: low-urgency PagerDuty, posted to Slack. Dashboard: ${local.accounts_celery_dashboard}"
    }
  }
}

resource "grafana_rule_group" "accounts_celery_prod" {
  name               = "accounts-celery-prod"
  folder_uid         = grafana_folder.accounts.uid
  interval_seconds   = 60
  disable_provenance = true

  dynamic "rule" {
    for_each = local.accounts_celery_prod_rules
    content {
      name           = rule.key
      condition      = "C"
      for            = rule.value.for
      no_data_state  = "OK"
      exec_err_state = "Error"
      labels = {
        severity = rule.value.severity
        cluster  = "mzla-eks-tb-prod01"
        service  = "accounts"
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = local.accounts_celery_runbook
      }

      data {
        ref_id         = "A"
        datasource_uid = local.victorialogs_ds_uid
        query_type     = "stats"
        relative_time_range {
          from = rule.value.window
          to   = 0
        }
        model = jsonencode({
          refId         = "A"
          datasource    = { type = "victoriametrics-logs-datasource", uid = local.victorialogs_ds_uid }
          editorMode    = "code"
          expr          = rule.value.expr
          queryType     = "stats"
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
            evaluator = { type = "gt", params = [rule.value.limit] }
            operator  = { type = "and" }
            query     = { params = ["C"] }
            reducer   = { type = "last", params = [] }
          }]
        })
      }
    }
  }
}
