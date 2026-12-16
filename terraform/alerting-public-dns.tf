# Thundermail names on public DNS resolvers (PE-Routing#40).
#
# Probe: blackbox-exporter on mzla-eks-shared01 (platform-infrastructure
# argocd/observability/vmscrapeconfig-public-dns.yaml, job="public-dns"). Each series is one
# resolver (label resolver, instance = resolver IP) x one dns_* module (one name and type).
# dns_control_root_servers_a is the control: if a resolver fails it, the resolver is down or
# unreachable from shared01, and its other results say nothing about our names. "Up" below
# means a resolver whose control passes.
#
#   a resolver that is up fails a name, at most half of those up fail it -> PublicResolverFailsThundermailName
#   more than half of the resolvers up fail a name, at least 3 are up    -> ThundermailNameFailsOnMostPublicResolvers
#   fewer than 3 of 6 resolvers up (control failing or missing)          -> PublicDnsProbesBlind
#   one resolver fails everything, control included                       -> no alert (dashboard only)
#
# The threshold of 3 assumes the 6 resolvers in the VMScrapeConfig; revisit it if that list
# changes size.
#
# The selectors pin cluster="mzla-eks-shared01" and source="": vmauth's e2e-testing user can
# write to the same tenant, but it always carries source="e2e-testing", so it cannot fake or
# hide these series.
#
# All rules are severity=warning: low-urgency PagerDuty -> Slack (#mzla-pages), no page, through
# the generic severity=warning route in alerting.tf, like the other Thundermail rules. Labels
# follow alerting-cloudflare-access.tf: cluster is where the probe runs, service is what it checks.
# They shipped paused and were unpaused on 2026-12-15, after 5.5 days of probe data in which none
# of them would have fired.
#
# That route groups by alertname only, and the PagerDuty title uses .CommonAnnotations.summary,
# which is empty when alerts in a group differ. So each summary is fixed text; the resolver and
# module are in the description.
#
# Runbook: docs/observability.md "Public resolver DNS checks" in platform-infrastructure.

locals {
  public_dns_selector = "job=\"public-dns\", cluster=\"mzla-eks-shared01\", source=\"\""
  public_dns_names    = "last_over_time(probe_success{${local.public_dns_selector}, module!=\"dns_control_root_servers_a\"}[11m])"
  public_dns_control  = "last_over_time(probe_success{${local.public_dns_selector}, module=\"dns_control_root_servers_a\"}[11m])"

  # Resolvers up: resolvers whose control passes, counted once each.
  public_dns_up = "count(count by (resolver) (${local.public_dns_control} == 1))"
  # Per name: the share of resolvers up that fail it, and whether more than half do.
  public_dns_failing_share = "(count by (module) ((${local.public_dns_names} == 0) and on (resolver) (${local.public_dns_control} == 1)) / on () group_left () ${local.public_dns_up})"
  public_dns_majority_fail = "(${local.public_dns_failing_share} > 0.5)"

  # How to reproduce a module with dig, for the annotations. Only the per-resolver rule has an
  # instance label; the majority rule is per module, so it names example resolvers instead.
  public_dns_dig_types = "where the dns_*_a modules are A for the host name, the dns_*_mx modules are MX for the zone, the dns_*_spf modules are TXT for the zone itself, and the dns_dmarc_* modules are TXT for _dmarc.<zone>"

  public_dns_rules = {
    PublicResolverFailsThundermailName = {
      # The Quad9 / mail.twc.com case: one resolver, our name only. Excludes resolvers whose
      # control fails and names that most resolvers fail (the next rule).
      expr    = "count by (resolver, instance, module) ((${local.public_dns_names} == 0) and on (resolver) (${local.public_dns_control} == 1) unless on (module) ${local.public_dns_majority_fail})"
      for     = "15m"
      summary = "A public DNS resolver fails a Thundermail name that other resolvers answer"
      detail  = "For 15 minutes the public resolver {{ $labels.resolver }} ({{ $labels.instance }}) has failed the blackbox check {{ $labels.module }}, while it still resolves the control name and most other resolvers answer the same query. Users whose DNS points at {{ $labels.resolver }} may not be able to reach Thundermail. Reproduce from any host: dig @{{ $labels.instance }} <name> <type>, ${local.public_dns_dig_types}. NXDOMAIN on 9.9.9.9 but NOERROR on 9.9.9.10 means Quad9's blocklist; SERVFAIL means the resolver cannot reach or validate our authoritative servers; a 0.0.0.0 or 146.112.61.x answer is a filter block page. If a deleted record was just restored, resolvers can keep answering NXDOMAIN for up to 30 minutes (the zones' negative TTL). The probe runs from AWS us-east-1, so it sees the resolver's nearest point of presence only. Tell Support, then contact the resolver operator."
    }
    ThundermailNameFailsOnMostPublicResolvers = {
      # More than half of the resolvers that are up fail the same name, and at least 3 are up:
      # the problem is our record or our authoritative DNS (Cloudflare), not a resolver.
      expr    = "${local.public_dns_majority_fail} and on () (${local.public_dns_up} >= 3)"
      for     = "15m"
      summary = "A Thundermail DNS name fails on most public resolvers"
      detail  = "For 15 minutes more than half of the public resolvers that answer the control name have failed the blackbox check {{ $labels.module }}, with at least 3 of the 6 answering the control. The record or the zone is broken at the source: check the record in the Cloudflare dashboard (thundermail.com and tb.pro are on Cloudflare DNS), recent DNS changes, and for A checks the ELB or CloudFront name the CNAME points at. Reproduce against a few of the resolvers, for example dig @9.9.9.9 <name> <type>, then @8.8.8.8 and @1.1.1.1, ${local.public_dns_dig_types}. If the MX check fails, check whether the MX was changed on purpose: the dns_*_mx modules require every MX to be mail.thundermail.com."
    }
    PublicDnsProbesBlind = {
      # Counts resolvers whose control passes, so a failing control and a missing series both
      # count against it: 5 of 6 series gone with one healthy still fires. Same threshold of 3
      # that ThundermailNameFailsOnMostPublicResolvers needs to say anything.
      expr    = "3 - (${local.public_dns_up} or vector(0)) > 0"
      for     = "15m"
      summary = "Public resolver DNS checks are not working"
      detail  = "For 15 minutes fewer than 3 of the 6 public resolvers have answered the control name a.root-servers.net (the rest failed it or have had no sample for 11 minutes), so the Thundermail public-DNS checks are blind. This is a problem with the probe, not with our DNS. On mzla-eks-shared01 check the blackbox-exporter pod in namespace monitoring, the VMScrapeConfig public-dns, and UDP and TCP 53 egress from the nodes through the NAT gateways."
    }
  }
}

resource "grafana_rule_group" "public_dns" {
  name               = "public-dns"
  folder_uid         = grafana_folder.thundermail.uid
  interval_seconds   = 60
  disable_provenance = true

  dynamic "rule" {
    for_each = local.public_dns_rules
    content {
      name           = rule.key
      condition      = "C"
      for            = rule.value.for
      is_paused      = false
      no_data_state  = "OK"
      exec_err_state = "Error"
      labels = {
        severity = "warning"
        cluster  = "mzla-eks-shared01"
        service  = "thundermail"
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = "https://github.com/thunderbird/platform-infrastructure/blob/main/docs/observability.md#public-resolver-dns-checks"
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
