# Neon data transfer for bizint's Matomo ingest
# (https://github.com/thunderbird/platform-infrastructure/issues/1989).
#
# Neon's OTel export has no transfer metric, so this uses the transformer pods' own
# network counters. The transformer talks only to Neon, so bytes received are Neon egress.
#
# The daily reconciliation legitimately reads 1-2.4 GB in one hour, at 06:30 or 07:30 UTC,
# so 06:00-10:00 UTC is excluded. A plain hourly threshold would fire every day. Over
# 2026-11-22 to 2026-12-22 this expression matched one burst: the 2026-12-21 catch-up.
#
# The threshold assumes the transformer reads each raw page twice. Once the single-read fix
# (matomo-ingest 0.1.13) is live, halve it.
resource "grafana_rule_group" "neon_transfer" {
  name               = "neon-transfer"
  folder_uid         = grafana_folder.core_services.uid
  interval_seconds   = 60
  disable_provenance = true

  rule {
    name           = "MatomoNeonReadBurst"
    condition      = "C"
    for            = "0s"
    no_data_state  = "OK"
    exec_err_state = "Error"
    labels = {
      severity = "warning"
      service  = "matomo-ingest"
    }
    annotations = {
      summary     = "Matomo transformer read {{ printf \"%.1f\" $values.B.Value }} GB from Neon in an hour, outside the daily reconciliation"
      description = "matomo-transform pods in namespace matomo-ingest-prod on mzla-eks-workloads01 received {{ printf \"%.1f\" $values.B.Value }} GB in the last hour, outside the 06:00-10:00 UTC reconciliation window. Usual cause: a catch-up or manual repair after failed imports. Check for failed or manual Jobs with `kubectl -n matomo-ingest-prod get jobs`, then compare with hourly transfer for the BI Data Warehouse project in the Neon console. No user impact; Neon includes 500 GB of public transfer per project per month."
      runbook_url = "https://github.com/thunderbird/bizint/blob/master/matomo_ingest/DEPLOYMENT.md"
    }

    data {
      ref_id         = "A"
      datasource_uid = local.victoriametrics_ds_uid
      relative_time_range {
        from = 3600
        to   = 0
      }
      model = jsonencode({
        refId         = "A"
        datasource    = { type = "prometheus", uid = local.victoriametrics_ds_uid }
        expr          = "(sum(increase(container_network_receive_bytes_total{cluster=\"mzla-eks-workloads01\",namespace=\"matomo-ingest-prod\",pod=~\"matomo-transform-.*\"}[1h])) / 1e9) unless on() (hour() >= 6 < 10)"
        instant       = true
        range         = false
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
          evaluator = { type = "gt", params = [1] }
          operator  = { type = "and" }
          query     = { params = ["C"] }
          reducer   = { type = "last", params = [] }
        }]
      })
    }
  }
}
