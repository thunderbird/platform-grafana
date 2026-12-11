# Thundermail (Stalwart) mail-flow warnings on mzla-eks-tb-prod01 (platform-infrastructure#1814).
# Warning only: low-urgency PagerDuty -> Slack. Shares local.victorialogs_ds_uid and
# local.thundermail_prod_logs with alerting-thundermail-prod.tf.
#
# DMARC and TLS reports go out on Stalwart's "report" queue and make up most outbound deliveries,
# deferrals and bounces. The Prometheus counters have no queue label, so the deferral and bounce
# rules read the logs and leave that queue out. Every log query ends in a stats pipe without
# `by`, which always returns one row, so the log rules never see no data.

locals {
  stalwart_prod_counter = "cluster=\"mzla-eks-tb-prod01\",namespace=\"thundermail\",job=\"stalwart-mgmt\""

  thundermail_prod_mail_log_rules = {
    ThundermailProdOutboundDeferralSpike = {
      expr      = <<-EOT
        _time:1h ${local.thundermail_prod_logs} "(queue.rescheduled)" -"queueName = \"report\"" | stats count() deferred
      EOT
      threshold = 79
      for       = "10m"
      summary   = "Stalwart on tb-prod logged 80 or more delivery retries in the last hour"
      detail    = "Stalwart on tb-prod rescheduled deliveries at least 80 times in the last hour on the remote (outbound) and local (into our mailboxes) queues. The report queue is left out. One stuck message retries about five times in its first hour, so this can be 15 or so messages. The queue.rescheduled line has no error text: take a queueId from it and search for that id to see the remote server's answer. One provider usually means a block or rate limit on our IP; the local queue means the store. Often fires with ThundermailProdOutboundDeliveriesStopped or ThundermailProdOutboundBounceSpike; treat them as one incident."
    }
    ThundermailProdOutboundBounceSpike = {
      expr      = <<-EOT
        _time:1h ${local.thundermail_prod_logs} "(delivery.dsn-perm-fail)" -"queueName = \"report\"" | stats count() bounced
      EOT
      threshold = 11
      for       = "10m"
      summary   = "Stalwart on tb-prod permanently failed 12 or more recipients in the last hour"
      detail    = "Stalwart on tb-prod gave up on at least 12 recipients permanently in the last hour, not counting the report queue. The senders get a bounce and the mail is not retried. Group the delivery.dsn-perm-fail lines by from first: one sender usually means a compromised account or a bad list, not our IP. The hostname and details fields give the remote MX and its answer; a 5.7.x from one provider usually means a blocklist or an SPF, DKIM or DMARC failure."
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
      detail    = "Over the last hour Stalwart on tb-prod answered 'Mailbox does not exist' or 'Relay not allowed' to more than 30% of the recipients offered on port 25, with at least 50 rejections. Group the rejections by remoteIp and by recipient domain. One or two sender IPs is usually spam aimed at made-up addresses and needs no action. 'Relay not allowed' for a domain we host means it is missing from the pods' local-domain list. 'Mailbox does not exist' for real accounts on every domain points at the directory."
    }
    ThundermailProdInboundAcceptedLow = {
      expr      = <<-EOT
        _time:1h ${local.thundermail_prod_logs} "listenerId = \"smtp\"" "(smtp.rcpt-to)" | stats count() accepted
      EOT
      threshold = 100
      lt        = true
      for       = "15m"
      summary   = "Stalwart on tb-prod accepted fewer than 100 inbound recipients on port 25 in the last hour"
      detail    = "Stalwart on tb-prod accepted fewer than 100 recipients on port 25 in the last hour, far below the quietest normal hour. Inbound mail is not reaching Stalwart or is being refused before RCPT: check the port 25 load balancer and its targets, security.ip-blocked lines on the smtp listener, and RCPT-time errors from the directory. It also fires when Stalwart's logs stop reaching VictoriaLogs."
    }
    ThundermailProdInboundAbuseBan = {
      expr      = <<-EOT
        _time:1h ${local.thundermail_prod_logs} "(security.abuse-ban)" "listenerId = \"smtp\"" | stats count() banned
      EOT
      threshold = 0
      for       = "0s"
      summary   = "Stalwart on tb-prod banned a sending IP on port 25"
      detail    = "Stalwart on tb-prod put at least one IP on its port 25 ban list in the last hour for too many failed recipients. A ban blocks every message from that IP for 4 hours, and large providers send from shared IPs. Look up the remoteIp in the security.abuse-ban line: if it belongs to a mail provider rather than a spam source, remove it from Stalwart's blocked IPs."
    }
  }

  thundermail_prod_mail_metric_rules = {
    ThundermailProdOutboundDeliveriesStopped = {
      # `or vector(0)`: Stalwart creates a counter on its first increment, so after a restart the
      # series can be missing exactly when delivery is broken.
      expr      = "sum(increase_pure({${local.stalwart_prod_counter},__name__=~\"(stalwart_)?delivery_delivered(_total)?\"}[30m])) or vector(0)"
      threshold = 3
      lt        = true
      for       = "10m"
      summary   = "Stalwart on tb-prod delivered fewer than 3 messages to remote servers in 30 minutes"
      detail    = "Stalwart on tb-prod made fewer than 3 successful remote deliveries in the last 30 minutes. Outbound mail, user mail and DMARC reports alike, is not leaving. Check delivery.connect-error, delivery.mx-lookup-failed and queue.rescheduled lines, DNS from the pods, and egress on port 25. It also fires while ThundermailProdStalwartScrapeDown is firing."
    }
    ThundermailProdOutboundQueueGrowing = {
      expr      = "(sum(increase_pure({${local.stalwart_prod_counter},__name__=~\"(stalwart_)?queue_(message|authenticated_message|dsn|autogenerated|report)_queued(_total)?\"}[1h])) or vector(0)) - (sum(increase_pure({${local.stalwart_prod_counter},__name__=~\"(stalwart_)?delivery_completed(_total)?\"}[1h])) or vector(0))"
      threshold = 300
      for       = "15m"
      summary   = "Stalwart's queue on tb-prod grew by more than 300 messages in the last hour"
      detail    = "Stalwart on tb-prod queued over 300 more messages than it finished in the last hour (finished means delivered or bounced for every recipient). Stalwart exports no queue-size gauge, so this is queued minus completed. Most queued mail is inbound mail for our own mailboxes, so this mainly catches local delivery or the store stalling; ThundermailProdOutboundDeliveriesStopped covers outbound. It takes up to an hour to fire and an hour to clear."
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
      exec_err_state = "Error"
      labels = {
        severity = "warning"
        cluster  = "mzla-eks-tb-prod01"
        service  = "thundermail"
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = "https://github.com/thunderbird/platform-infrastructure/issues/1814"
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
        runbook_url = "https://github.com/thunderbird/platform-infrastructure/issues/1814"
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
