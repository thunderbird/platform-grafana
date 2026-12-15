locals {
  accounts_prod_celery_logs    = "cluster:=\"mzla-eks-tb-prod01\" namespace:=\"accounts\" container:accounts-celery*"
  accounts_prod_celery_prefix  = "^\\\\[[^\\\\]]+\\\\] "
  accounts_prod_celery_pods    = "kubectl -n accounts get pods -l 'app.kubernetes.io/name=accounts,app.kubernetes.io/component in (celery,celery-critical,celery-low)'"
  accounts_prod_celery_grep    = "kubectl -n accounts logs -l 'app.kubernetes.io/name=accounts,app.kubernetes.io/component in (celery,celery-critical,celery-low)' --tail=500 --prefix | grep -e celery-queue -e 'Discarding revoked'"
  accounts_prod_celery_runbook = "https://github.com/thunderbird/thunderbird-accounts/blob/main/docs/tasks.rst#queue-monitoring"
  accounts_prod_celery_explore = "${var.grafana_url}/explore?schemaVersion=1&orgId=1&panes=${urlencode(jsonencode({
    a = {
      datasource = local.victorialogs_ds_uid
      queries = [{
        refId      = "A"
        datasource = { type = "victoriametrics-logs-datasource", uid = local.victorialogs_ds_uid }
        editorMode = "code"
        expr       = "${local.accounts_prod_celery_logs} (\"[celery-queue-wait]\" or \"[celery-queue-depth]\" or \"Discarding revoked task\")"
      }]
      range = { from = "now-1h", to = "now" }
    }
  }))}"

  accounts_prod_celery_wait_tasks = join(", ", [for t in [
    "subscription.tasks.paddle_transaction_event",
    "subscription.tasks.paddle_subscription_event",
    "subscription.tasks.paddle_product_event",
    "celery.tasks.report_queue_depths",
  ] : "thunderbird_accounts.${t}"])
  accounts_prod_celery_wait_limit          = 30
  accounts_prod_celery_min_reports         = 4
  accounts_prod_celery_max_discard_minutes = 2
  accounts_prod_celery_backlog_limits      = { celery = 20, low = 200 }

  accounts_prod_celery_rules = {
    AccountsProdCeleryCriticalStalled = {
      severity   = "page"
      window     = 900
      expr       = "_time:900s ${local.accounts_prod_celery_logs} | extract_regexp \"${local.accounts_prod_celery_prefix}(?:\\\\[celery-queue-depth\\\\] queue=(?P<report>critical) depth=[0-9]+|Discarding revoked task: thunderbird_accounts\\\\.celery\\\\.tasks\\\\.report_queue_depths\\\\[(?P<discarded>[0-9a-f-]+)\\\\])$\" | stats by (_time:1m) count() lines, count() if (report:=critical) reports, count() if (_time:300s discarded:*) discarded | stats sum(lines) lines, sum(reports) reports, count() if (discarded:>0) discard_minutes | filter lines:>0 (reports:<${local.accounts_prod_celery_min_reports} or discard_minutes:>${local.accounts_prod_celery_max_discard_minutes}) | stats count() stalled"
      limit      = 0
      for        = "0s"
      no_data    = "OK"
      exec_error = "KeepLast"
      summary    = "Accounts Celery on tb-prod: the critical queue is not running its per-minute depth report"
      detail     = "In the last 15 minutes Accounts Celery on mzla-eks-tb-prod01 logged fewer than ${local.accounts_prod_celery_min_reports} [celery-queue-depth] reports (about 15 are expected), or discarded expired reports in more than ${local.accounts_prod_celery_max_discard_minutes} of the last 5 minutes, while its workers kept logging. The report is a beat task on the critical queue that expires after 60 s, so this means beat is down, nothing is taking critical tasks within a minute, or Redis is down. Paddle webhooks and mailbox activation run on that queue. Beat runs in the accounts-celery pods; critical is consumed by the Deployment whose CELERY_WORKER_QUEUES includes it (accounts-celery-critical, or accounts-celery when that variable is unset). Check the pods: ${local.accounts_prod_celery_pods}. Check the log lines: ${local.accounts_prod_celery_grep}. Logs: ${local.accounts_prod_celery_explore}"
    }
    AccountsProdCeleryCriticalWait = {
      severity   = "page"
      window     = 300
      expr       = "_time:300s ${local.accounts_prod_celery_logs} \"[celery-queue-wait]\" | extract_regexp \"${local.accounts_prod_celery_prefix}\\\\[celery-queue-wait\\\\] task=(?P<task>\\\\S+) queue=\\\\S+ wait_seconds=(?P<wait>[0-9]+\\\\.[0-9]+)$\" | filter task:in(${local.accounts_prod_celery_wait_tasks}) | stats quantile(0.5, wait) wait_p50, count() tasks | filter tasks:>=5 | fields wait_p50"
      limit      = local.accounts_prod_celery_wait_limit
      for        = "10m"
      no_data    = "KeepLast"
      exec_error = "KeepLast"
      summary    = "Accounts Celery on tb-prod: Paddle tasks have waited over ${local.accounts_prod_celery_wait_limit} s for 10 minutes"
      detail     = "For 10 minutes, the median queue wait of Paddle webhook tasks and the per-minute depth report on mzla-eks-tb-prod01 has been over ${local.accounts_prod_celery_wait_limit} s in every 5-minute window{{ with $values.B }} ({{ printf \"%.1f\" .Value }} s at the last evaluation){{ end }}. Mailbox activation for new subscribers is delayed by about as much. Find what is holding the critical workers: ${local.accounts_prod_celery_pods}, then ${local.accounts_prod_celery_grep}. Scale the Deployment that consumes critical (accounts-celery-critical, or accounts-celery when its CELERY_WORKER_QUEUES is unset). The depth report expires after 60 s, so with little Paddle traffic a longer stall leaves too few samples for this rule; AccountsProdCeleryCriticalStalled covers that case. Logs: ${local.accounts_prod_celery_explore}"
    }
    AccountsProdCeleryBacklog = {
      severity   = "warning"
      window     = 600
      expr       = "_time:600s ${local.accounts_prod_celery_logs} \"[celery-queue-depth]\" | extract_regexp \"${local.accounts_prod_celery_prefix}\\\\[celery-queue-depth\\\\] queue=(?P<queue>\\\\S+) depth=(?P<depth>[0-9]+)$\" | stats by (queue) min(depth) depth, count() reports | filter reports:>=8 (${join(" or ", [for q, limit in local.accounts_prod_celery_backlog_limits : "(queue:=${q} depth:>${limit})"])}) | fields queue, depth"
      limit      = 0
      for        = "0s"
      no_data    = "OK"
      exec_error = "Error"
      summary    = "Accounts Celery on tb-prod: the {{ $labels.queue }} queue has a backlog that has not drained for 10 minutes"
      detail     = "Every depth report in the last 10 minutes (at least 8) showed the Accounts Celery {{ $labels.queue }} queue on mzla-eks-tb-prod01 above its limit{{ with $values.B }}, with at least {{ printf \"%.0f\" .Value }} waiting tasks{{ end }}. Limits: ${join(", ", [for q, limit in local.accounts_prod_celery_backlog_limits : "${q} ${limit}"])}. The low queue is telemetry and the celery queue is background work; Paddle and activation run on critical and page separately. Check that the Deployment consuming that queue has enough workers: ${local.accounts_prod_celery_pods}. Warning only: low-urgency PagerDuty, posted to Slack. Logs: ${local.accounts_prod_celery_explore}"
    }
    AccountsProdCeleryDefaultQueueStalled = {
      severity   = "page"
      paused     = false
      window     = 1800
      expr       = "_time:1800s cluster:=\"mzla-eks-tb-prod01\" namespace:=\"accounts\" | math floor(_time / 60000000000) as minute | stats count() if (container:accounts-celery* \"purge_stale_test_allow_list_entries\" \"succeeded in\") beats, count_uniq(minute) minutes | math beats + max(25 - minutes, 0) * 1000 as beats | fields beats"
      limit      = 8
      lt         = true
      for        = "15m"
      no_data    = "OK"
      exec_error = "KeepLast"
      summary    = "Accounts Celery on tb-prod: the default queue has stopped running its per-minute beat task"
      detail     = "For 15 minutes, Accounts Celery on mzla-eks-tb-prod01 has finished fewer than 8 runs of purge_stale_test_allow_list_entries in each 30-minute window (30 expected). It only fires when the accounts namespace logged in at least 25 of those 30 minutes, so a log-shipping gap does not page. Beat sends that task every minute on the default celery queue, which on tb-prod today also carries Paddle webhooks and mailbox activation. Either the queue has a long backlog, the workers are stuck, beat is down, the accounts-redis broker is down, or the Accounts database is failing the task. It fires about 40 minutes after tasks stop. On 2026-11-20 a backlog of Stalwart telemetry tasks held it under 8 for about an hour. Check the pods: ${local.accounts_prod_celery_pods}. Then `kubectl -n accounts logs -l 'app.kubernetes.io/name=accounts,app.kubernetes.io/component in (celery,celery-critical,celery-low)' --tail=500 --prefix | grep purge_stale_test_allow_list_entries`: Sending lines without succeeded lines mean a backlog, stuck workers or database errors; no Sending lines mean beat is down. If an AccountsProdRedis alert is firing, start there. If that task is renamed or removed from the beat schedule, update this rule."
    }
  }
}

resource "grafana_rule_group" "accounts_prod_celery" {
  name               = "accounts-prod-celery-logs"
  folder_uid         = grafana_folder.accounts.uid
  interval_seconds   = 60
  disable_provenance = true

  dynamic "rule" {
    for_each = local.accounts_prod_celery_rules
    content {
      name           = rule.key
      condition      = "C"
      for            = rule.value.for
      no_data_state  = rule.value.no_data
      exec_err_state = rule.value.exec_error
      is_paused      = lookup(rule.value, "paused", true) && !var.accounts_celery_alerts_enabled
      labels = {
        severity = rule.value.severity
        cluster  = "mzla-eks-tb-prod01"
        service  = "accounts"
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = local.accounts_prod_celery_runbook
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
            evaluator = { type = lookup(rule.value, "lt", false) ? "lt" : "gt", params = [rule.value.limit] }
            operator  = { type = "and" }
            query     = { params = ["C"] }
            reducer   = { type = "last", params = [] }
          }]
        })
      }
    }
  }
}
