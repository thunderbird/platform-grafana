# Thundermail names on public DNS resolvers (PE-Routing#40).
#
# Probe: blackbox-exporter on mzla-eks-shared01 (platform-infrastructure
# argocd/observability/vmscrapeconfig-public-dns.yaml, job="public-dns"). Each series is one
# resolver (label resolver, instance = resolver IP) x one dns_* module (one name and type).
# dns_control_example_com_a is the control: if a resolver fails it, the resolver is down or
# unreachable from shared01, and its other results say nothing about our names.
#
#   one resolver fails a name, control OK, others resolve it -> PublicResolverFailsThundermailName
#   every resolver fails a name (most controls OK)           -> ThundermailNameFailsOnAllPublicResolvers
#   fewer than 3 of 6 controls pass (failing or missing)     -> PublicDnsProbesBlind
#   one resolver fails everything, control included          -> no alert (dashboard only)
#
# Routing: the service="thundermail-dns" route in alerting.tf sends every rule here to the
# low-urgency PagerDuty contact point (Slack #mzla-pages through the PagerDuty integration),
# whatever the severity, so none of them can page. Support Slack is not wired: there is no
# Support Slack contact point in this repo. When one exists, add a sibling route for it above
# that one with continue = true.
#
# All rules are severity=warning and ship paused until the probe has read 1 everywhere for
# a few days.
#
# Runbook: docs/observability.md "Public resolver DNS checks" in platform-infrastructure.

locals {
  public_dns_names   = "probe_success{job=\"public-dns\", module!=\"dns_control_example_com_a\"}"
  public_dns_control = "probe_success{job=\"public-dns\", module=\"dns_control_example_com_a\"}"

  public_dns_rules = {
    PublicResolverFailsThundermailName = {
      # The Quad9 / mail.twc.com case: one resolver, our name only. Excludes resolvers whose
      # control fails and names that fail everywhere (the next rule).
      expr    = "count by (resolver, instance, module) ((${local.public_dns_names} == 0) and on (resolver) (${local.public_dns_control} == 1) unless on (module) (max by (module) (${local.public_dns_names}) == 0))"
      for     = "15m"
      summary = "{{ $labels.resolver }} ({{ $labels.instance }}) fails {{ $labels.module }} while other resolvers answer it"
      detail  = "For 15 minutes the public resolver {{ $labels.resolver }} ({{ $labels.instance }}) has failed the blackbox check {{ $labels.module }}, while it still resolves the control name and at least one other resolver answers the same query. Users whose DNS points at {{ $labels.resolver }} may not be able to reach Thundermail. Reproduce from any host: dig @{{ $labels.instance }} <name> <type> (name and type are in the module name). NXDOMAIN on 9.9.9.9 but NOERROR on 9.9.9.10 means Quad9's blocklist; SERVFAIL means the resolver cannot reach or validate our authoritative servers; a 0.0.0.0 or 146.112.61.x answer is a filter block page. The probe runs from AWS us-east-1, so it sees the resolver's nearest point of presence only. Tell Support, then contact the resolver operator."
    }
    ThundermailNameFailsOnAllPublicResolvers = {
      # Every resolver fails the same name while at least 3 of 6 controls pass: the problem is
      # our record or our authoritative DNS (Cloudflare), not a resolver.
      expr    = "count by (module) (max by (module) (${local.public_dns_names}) == 0) and on () (count(${local.public_dns_control} == 1) >= 3)"
      for     = "5m"
      summary = "{{ $labels.module }} fails on every public resolver"
      detail  = "For 5 minutes every public resolver has failed the blackbox check {{ $labels.module }}, while most of them resolve the control name. The record or the zone is broken at the source: check the record in the Cloudflare dashboard (thundermail.com and tb.pro are on Cloudflare DNS), recent external-dns or manual DNS changes, and for A checks the ELB or CloudFront name the CNAME points at. If the MX check fails, check whether the MX was changed on purpose: the dns_*_mx modules pin mail.thundermail.com."
    }
    PublicDnsProbesBlind = {
      # Counts healthy controls, so a failing control and a missing series both count against
      # it: 5 of 6 series gone with one healthy still fires. Same threshold of 3 that
      # ThundermailNameFailsOnAllPublicResolvers needs to say anything.
      expr    = "3 - (count(${local.public_dns_control} == 1) or vector(0)) > 0"
      for     = "15m"
      summary = "Public resolver DNS checks are not working"
      detail  = "For 15 minutes fewer than 3 of the 6 public resolvers have answered the control name example.com (the rest failed it or have no series), so the Thundermail public-DNS checks are blind. This is a problem with the probe, not with our DNS. On mzla-eks-shared01 check the blackbox-exporter pod in namespace monitoring, the VMScrapeConfig public-dns, and UDP 53 egress from the nodes through the NAT gateways."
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
      is_paused      = true
      no_data_state  = "OK"
      exec_err_state = "Error"
      labels = {
        severity = "warning"
        cluster  = "mzla-eks-shared01"
        service  = "thundermail-dns"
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
