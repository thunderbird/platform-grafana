# Thundermail (Stalwart) mail-flow warnings on mzla-eks-tb-prod01 (platform-infrastructure#1995).
# Warning only: low-urgency PagerDuty -> Slack. Shares local.victorialogs_ds_uid and
# local.thundermail_prod_logs with alerting-thundermail-prod.tf.
#
# The Prometheus counters have no queue label, so the retry and bounce rules read the logs to
# leave out Stalwart's DMARC/TLS "report" queue. Each log query has a stats pipe without `by`,
# which always returns one row, so the log rules never see no data.

locals {
  thundermail_prod_stalwart_sel = "cluster=\"mzla-eks-tb-prod01\",namespace=\"thundermail\",job=\"stalwart-mgmt\""
  thundermail_prod_mail_runbook = "https://github.com/thunderbird/platform-infrastructure/issues/1995"

  thundermail_prod_mail_log_rules = {
    ThundermailProdDeliveryRetrySpike = {
      expr      = <<-EOT
        _time:1h ${local.thundermail_prod_logs} "(queue.rescheduled)" -"queueName = \"report\"" | stats count() deferred
      EOT
      threshold = 59
      for       = "10m"
      summary   = "Stalwart on tb-prod logged 60 or more delivery retries in the last hour"
      detail    = "Stalwart on tb-prod rescheduled deliveries at least 60 times in the last hour on the remote (outbound) and local (into our mailboxes) queues; the report queue is left out. One stuck message retries about five times in its first hour. The queue.rescheduled line has no error text: the remote server's answer is on the delivery.* lines with the same queueId. Mostly remote means a provider blocking or rate-limiting us; mostly local means local delivery or the store. If a Thundermail Postgres or Redis alert is firing, that is the cause. Usually shares a cause with ThundermailProdOutboundDeliveriesStopped or ThundermailProdBounceSpike. Clears up to an hour after retries stop."
    }
    ThundermailProdBounceSpike = {
      expr      = <<-EOT
        _time:1h ${local.thundermail_prod_logs} "(delivery.dsn-perm-fail)" -"queueName = \"report\"" | stats count() bounced
      EOT
      threshold = 9
      for       = "10m"
      summary   = "Stalwart on tb-prod permanently failed 10 or more recipients in the last hour"
      detail    = "Stalwart on tb-prod gave up on at least 10 recipients permanently in the last hour, not counting the report queue. The senders get a bounce and the mail is not retried. Check the from, hostname and details values in the delivery.dsn-perm-fail lines. One sender usually means a compromised account or a bad list. A 5.7.x answer from one provider usually means a blocklist or an SPF, DKIM or DMARC failure, and often comes with ThundermailProdDeliveryRetrySpike. A timeout means a message expired after days of retries. Clears up to an hour after bounces stop."
    }
    ThundermailProdInboundRejectSpike = {
      # Accepted recipients log smtp.rcpt-to; rejected ones log only the rejection. The min/max
      # term zeroes the ratio below 50 rejections, so a quiet hour cannot fire on a handful.
      expr      = <<-EOT
        _time:1h ${local.thundermail_prod_logs} "listenerId = \"smtp\"" ("(smtp.rcpt-to)" or "(smtp.mailbox-does-not-exist)" or "(smtp.relay-not-allowed)") | stats count() if ("(smtp.rcpt-to)") accepted, count() if ("(smtp.mailbox-does-not-exist)" or "(smtp.relay-not-allowed)") rejected | math rejected / max(rejected + accepted, 1) * min(max(rejected - 49, 0), 1) as reject_ratio | fields reject_ratio
      EOT
      threshold = 0.3
      for       = "15m"
      summary   = "Stalwart on tb-prod is rejecting over 30% of inbound recipients on port 25"
      detail    = "Over the last hour Stalwart on tb-prod answered 'Mailbox does not exist' or 'Relay not allowed' to more than 30% of the recipients offered on port 25, with at least 50 rejections. Group the rejections by sender (remoteIp, logged as a /24) and by recipient. A few senders aimed at made-up addresses is spam and needs no action; the runbook covers other known causes. 'Relay not allowed' for a domain we host means it is missing from the pods' local-domain list. 'Mailbox does not exist' for real accounts on every domain points at the directory. ThundermailProdLocalRecipientRejected covers the same rejections for signed-in senders. Clears up to an hour after the rejections stop."
    }
    ThundermailProdInboundAcceptedLow = {
      expr      = <<-EOT
        _time:1h ${local.thundermail_prod_logs} "listenerId = \"smtp\"" "(smtp.rcpt-to)" | stats count() accepted
      EOT
      threshold = 100
      lt        = true
      for       = "15m"
      summary   = "Stalwart on tb-prod accepted fewer than 100 inbound recipients on port 25 in the last hour"
      detail    = "Stalwart on tb-prod accepted fewer than 100 recipients on port 25 in the last hour. It fires about an hour after inbound mail stops; a partial drop does not fire. Compare smtp.ehlo with smtp.rcpt-to on the smtp listener. If smtp.ehlo is also near zero, mail is not arriving: check MX, the port 25 load balancer and its targets. If smtp.ehlo is normal, Stalwart is refusing it: check security.ip-blocked, smtp.rate-limit-exceeded and errors on the smtp listener. If ThundermailProdStalwartScrapeDown or ThundermailProdDeploymentUnavailable is paging, that is the cause. It also fires when Stalwart's logs stop reaching VictoriaLogs, which leaves the other log rules blind."
    }
    ThundermailProdInboundAbuseBan = {
      expr      = <<-EOT
        _time:1h ${local.thundermail_prod_logs} "(security.abuse-ban)" "listenerId = \"smtp\"" | stats count() banned
      EOT
      threshold = 0
      for       = "0s"
      summary   = "Stalwart on tb-prod banned a sending IP on port 25"
      detail    = "Stalwart on tb-prod banned at least one sending IP on port 25 in the last hour, and refuses all mail from it until the ban expires. The log shows the IP as a /24. Check who the sender is before deciding whether to unban; follow the runbook. Clears an hour after the last ban, whether or not the IP is still blocked."
    }
  }

  thundermail_prod_mail_metric_rules = {
    ThundermailProdOutboundDeliveriesStopped = {
      # `or vector(0)`: Stalwart creates a counter on its first increment, so after a restart the
      # series can be missing exactly when delivery is broken. The `up` guard returns nothing when
      # Stalwart or its scrape is down, which the scrape-down page already covers.
      expr      = "(sum(increase_pure({${local.thundermail_prod_stalwart_sel},__name__=~\"(stalwart_)?delivery_delivered(_total)?\"}[30m])) or vector(0)) and on () (sum(up{${local.thundermail_prod_stalwart_sel}}) > 0)"
      threshold = 10
      lt        = true
      for       = "10m"
      summary   = "Stalwart on tb-prod made fewer than 10 successful remote deliveries in 30 minutes"
      detail    = "Stalwart on tb-prod delivered to fewer than 10 remote recipients in the last 30 minutes, counting user mail and DMARC/TLS reports together. Outbound mail is not leaving. It fires within about 40 minutes of delivery stopping and clears soon after it resumes. Check delivery.connect-error, delivery.start-tls-error and delivery.mx-lookup-failed lines, DNS from the pods, and egress on port 25. Usually shares a cause with ThundermailProdDeliveryRetrySpike."
    }
    ThundermailProdQueueGrowing = {
      expr      = "(sum(increase_pure({${local.thundermail_prod_stalwart_sel},__name__=~\"(stalwart_)?queue_(message|authenticated_message|dsn|autogenerated|report)_queued(_total)?\"}[1h])) or vector(0)) - (sum(increase_pure({${local.thundermail_prod_stalwart_sel},__name__=~\"(stalwart_)?delivery_completed(_total)?\"}[1h])) or vector(0))"
      threshold = 200
      for       = "15m"
      summary   = "Stalwart's queue on tb-prod grew by more than 200 messages in the last hour"
      detail    = "Stalwart on tb-prod queued over 200 more messages than it finished in the last hour (finished means delivered or bounced for every recipient). Stalwart exports no queue-size gauge, so this is queued minus completed. It mainly catches local delivery or the queue getting stuck while mail still arrives; a store that is fully down stops queueing too, so look for a Postgres alert. It measures growth, not size, so clearing does not mean the backlog is gone. Local stalls also show as ThundermailProdDeliveryRetrySpike on the local queue; outbound stalls as ThundermailProdOutboundDeliveriesStopped."
    }
  }
}

resource "grafana_rule_group" "thundermail_prod_mail_logs" {
  name               = "thundermail-prod-mail-logs"
  folder_uid         = grafana_folder.thundermail.uid
  interval_seconds   = 300
  disable_provenance = true

  dynamic "rule" {
    for_each = local.thundermail_prod_mail_log_rules
    content {
      name           = rule.key
      condition      = "C"
      for            = rule.value.for
      no_data_state  = "OK"
      exec_err_state = "KeepLast"
      labels = {
        severity = "warning"
        cluster  = "mzla-eks-tb-prod01"
        service  = "thundermail"
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = local.thundermail_prod_mail_runbook
      }

      data {
        ref_id         = "A"
        datasource_uid = local.victorialogs_ds_uid
        query_type     = "stats"
        relative_time_range {
          from = 3600
          to   = 0
        }
        model = jsonencode({
          refId         = "A"
          datasource    = { type = "victoriametrics-logs-datasource", uid = local.victorialogs_ds_uid }
          editorMode    = "code"
          expr          = trimspace(rule.value.expr)
          queryType     = "stats"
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
            type      = "query"
            evaluator = { type = lookup(rule.value, "lt", false) ? "lt" : "gt", params = [rule.value.threshold] }
            operator  = { type = "and" }
            query     = { params = ["C"] }
            reducer   = { type = "last", params = [] }
          }]
        })
      }
    }
  }
}

resource "grafana_rule_group" "thundermail_prod_mail" {
  name               = "thundermail-prod-mail"
  folder_uid         = grafana_folder.thundermail.uid
  interval_seconds   = 60
  disable_provenance = true

  dynamic "rule" {
    for_each = local.thundermail_prod_mail_metric_rules
    content {
      name           = rule.key
      condition      = "C"
      for            = rule.value.for
      no_data_state  = "OK"
      exec_err_state = "Error"
      labels = {
        severity = "warning"
        cluster  = "mzla-eks-tb-prod01"
        service  = "thundermail"
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = local.thundermail_prod_mail_runbook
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
            type      = "query"
            evaluator = { type = lookup(rule.value, "lt", false) ? "lt" : "gt", params = [rule.value.threshold] }
            operator  = { type = "and" }
            query     = { params = ["C"] }
            reducer   = { type = "last", params = [] }
          }]
        })
      }
    }
  }
}
