# ElastiCache Redis behind tb-prod Thundermail and Accounts (platform-infrastructure#1936).
#
# What runs in the tb-prod account (689951664252, eu-central-1):
#   - stalwart-redis-thundermail: Stalwart's in-memory store and cluster coordinator. Primary and
#     replica with automatic failover.
#   - accounts-redis: Accounts Django cache and Celery broker. One node, no replica.
# Not covered here: tb-prod-appointment-main (Appointment does not page) and stalwart-redis, which
# no tb-prod overlay references. There is no RDS in this account; the Postgres for Thundermail,
# Accounts and Keycloak-customer is on Neon.
#
# Before editing:
#   - ElastiCache metrics carry only CacheClusterId and CacheNodeId, not the replication group, so
#     each query is a SEARCH over the group's node ids. A node added to a group needs its id added
#     to nodes below.
#   - IsMaster summed over the group is 1 while a primary exists. The max over 5 minutes plus the
#     5m pending period rides out a failover, so the page comes after about 10 minutes without a
#     primary. No data means no node is reporting, so that rule pages on no data.
#   - The connections rule catches Redis that is up but unreachable (security group, TLS, maxclients).
#     An idle node holds about 4 internal connections. Over the 7 days to 2026-12-11 the busiest
#     node never had fewer than 15 (Thundermail) or 64 (Accounts).
#   - Evictions page only when they continue: one eviction stays in the 10-minute window for at
#     most 10 evaluations, which is shorter than the 10m pending period.
#   - Both groups use volatile-lru, which only evicts keys with a TTL. Writes of keys without one
#     (the Celery broker's) fail with OOM instead, with no eviction counted, hence the memory rules.
#   - exec_err_state is KeepLast, as on the Accounts ALB rules, so a transient CloudWatch or STS error
#     does not page. A lasting error shows as rule health Error in Grafana.
#   - Summaries carry no labels: the page route groups by alertname, and PagerDuty titles use
#     CommonAnnotations.summary, which is empty when two instances disagree.

locals {
  tb_prod_redis = {
    ThundermailProd = {
      folder_uid = grafana_folder.thundermail.uid
      service    = "thundermail"
      group      = "stalwart-redis-thundermail"
      nodes      = ["stalwart-redis-thundermail-001", "stalwart-redis-thundermail-002"]
      impact     = "Stalwart loses its in-memory store and cluster coordinator, so rate limits, OAuth codes and cross-pod cache invalidation on mail.thundermail.com stop working."
      evicted    = "Stalwart is losing in-memory entries with a TTL, such as rate limit counters and OAuth codes."
    }
    AccountsProd = {
      folder_uid = grafana_folder.accounts.uid
      service    = "accounts"
      group      = "accounts-redis"
      nodes      = ["accounts-redis-001"]
      impact     = "accounts.tb.pro loses its Django cache and Celery broker, so requests that use the cache fail and background jobs stop."
      evicted    = "Accounts is losing Django cache entries and Celery results. Broker queues have no TTL and are not evicted, but their writes fail once memory is full."
    }
  }

  tb_prod_redis_triage = "Check the replication group in the ElastiCache console or with `aws elasticache describe-replication-groups` in the tb-prod account (689951664252, eu-central-1), and its recent events with `aws elasticache describe-events`."

  tb_prod_redis_rules = {
    for prefix, r in local.tb_prod_redis : prefix => {
      "${prefix}RedisNoPrimary" = {
        severity  = "page"
        metric    = "IsMaster"
        stat      = "Maximum"
        agg       = "SUM"
        window    = 300
        reducer   = "max"
        evaluator = { type = "lt", params = [1] }
        for       = "5m"
        no_data   = "Alerting"
        summary   = "ElastiCache ${r.group} on tb-prod has no primary"
        detail    = "No node in ElastiCache replication group ${r.group} has reported as primary for about 10 minutes, or none has reported at all. ${r.impact} ${local.tb_prod_redis_triage} If the events show a patch or node replacement, it should recover by itself; silence this rule before applying ElastiCache service updates."
      }
      "${prefix}RedisNoClients" = {
        severity  = "page"
        metric    = "CurrConnections"
        stat      = "Minimum"
        agg       = "MAX"
        window    = 300
        reducer   = "max"
        evaluator = { type = "lt", params = [8] }
        for       = "10m"
        no_data   = "OK"
        summary   = "ElastiCache ${r.group} on tb-prod has no client connections"
        detail    = "Every node in ElastiCache replication group ${r.group} has had fewer than 8 connections for 10 minutes, which is only ElastiCache's own. Redis is up but the ${r.service} pods are not connected. ${r.impact} Check the pods' logs for Redis errors, then the security groups, TLS and auth settings between the pods and the cache. ${local.tb_prod_redis_triage}"
      }
      "${prefix}RedisEvictions" = {
        severity  = "page"
        metric    = "Evictions"
        stat      = "Sum"
        agg       = "SUM"
        window    = 600
        reducer   = "sum"
        evaluator = { type = "gt", params = [0] }
        for       = "10m"
        no_data   = "OK"
        summary   = "ElastiCache ${r.group} on tb-prod keeps evicting keys"
        detail    = "ElastiCache replication group ${r.group} has evicted keys in every 10-minute window for 10 minutes, so it is out of memory. ${r.evicted} ${local.tb_prod_redis_triage} Check DatabaseMemoryUsagePercentage and which keys are growing, then scale the node type."
      }
      "${prefix}RedisMemoryFull" = {
        severity  = "page"
        metric    = "DatabaseMemoryUsagePercentage"
        stat      = "Maximum"
        agg       = "MAX"
        window    = 600
        reducer   = "last"
        evaluator = { type = "gt", params = [95] }
        for       = "5m"
        no_data   = "OK"
        summary   = "ElastiCache ${r.group} on tb-prod is out of memory"
        detail    = "A node in ElastiCache replication group ${r.group} has used more than 95% of its memory for 5 minutes. It is evicting keys that have a TTL and failing writes of keys that do not. ${r.impact} ${local.tb_prod_redis_triage} Find which keys are growing, then scale the node type."
      }
      "${prefix}RedisMemoryHigh" = {
        severity  = "warning"
        metric    = "DatabaseMemoryUsagePercentage"
        stat      = "Maximum"
        agg       = "MAX"
        window    = 600
        reducer   = "last"
        evaluator = { type = "gt", params = [80] }
        for       = "15m"
        no_data   = "OK"
        summary   = "ElastiCache ${r.group} on tb-prod is over 80% of its memory"
        detail    = "A node in ElastiCache replication group ${r.group} has used more than 80% of its memory for 15 minutes. Once full it evicts keys that have a TTL and fails writes of keys that do not. ${local.tb_prod_redis_triage}"
      }
    }
  }
}

resource "grafana_rule_group" "tb_prod_redis" {
  for_each = local.tb_prod_redis

  name               = "${each.value.service}-prod-redis"
  folder_uid         = each.value.folder_uid
  interval_seconds   = 60
  disable_provenance = true

  dynamic "rule" {
    for_each = local.tb_prod_redis_rules[each.key]
    content {
      name           = rule.key
      condition      = "C"
      for            = rule.value.for
      no_data_state  = rule.value.no_data
      exec_err_state = "KeepLast"
      labels = {
        severity = rule.value.severity
        cluster  = "mzla-eks-tb-prod01"
        service  = each.value.service
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = "https://github.com/thunderbird/platform-infrastructure/issues/1936"
      }

      data {
        ref_id         = "A"
        datasource_uid = grafana_data_source.cloudwatch_tb_prod.uid
        relative_time_range {
          from = rule.value.window
          to   = 0
        }
        model = jsonencode({
          refId            = "A"
          datasource       = { type = "cloudwatch", uid = grafana_data_source.cloudwatch_tb_prod.uid }
          queryMode        = "Metrics"
          region           = "eu-central-1"
          metricQueryType  = 0
          metricEditorMode = 1
          expression       = "${rule.value.agg}(SEARCH('{AWS/ElastiCache,CacheClusterId,CacheNodeId} MetricName=\"${rule.value.metric}\" (${join(" OR ", [for n in each.value.nodes : "CacheClusterId=\"${n}\""])})', '${rule.value.stat}', 60))"
          period           = "60"
          id               = ""
          intervalMs       = 60000
          maxDataPoints    = 43200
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
          reducer    = rule.value.reducer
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
            evaluator = rule.value.evaluator
            operator  = { type = "and" }
            query     = { params = ["C"] }
            reducer   = { type = "last", params = [] }
          }]
        })
      }
    }
  }
}
