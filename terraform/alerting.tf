# Grafana alerting -> PagerDuty (issues 136 / 80).
# Native PagerDuty contact point (Events API v2). Routing key from Secrets
# Manager; never committed. NOTE: the key WILL be written to Terraform state
# in plaintext (state bucket is SSE-KMS + locked down -- accepted risk).

data "aws_secretsmanager_secret_version" "pagerduty_routing_key" {
  secret_id = "mzla/shared-services/pagerduty-routing-key"
}

locals {
  # sensitive() so the value renders as (sensitive value) anywhere it surfaces.
  pagerduty_routing_key = sensitive(data.aws_secretsmanager_secret_version.pagerduty_routing_key.secret_string)
}

resource "grafana_contact_point" "pagerduty_platform_infra" {
  name = "pagerduty-platform-infra"

  # TF-provisioned alerting resources are otherwise read-only in the UI and can
  # error on re-apply; disable_provenance keeps them editable/idempotent.
  disable_provenance = true

  pagerduty {
    integration_key = local.pagerduty_routing_key
    severity        = "critical"
    class           = "grafana-alert"
    component       = "platform-infra"
    # Concise one-liner for the PD incident title / Slack (#mzla-pages). The
    # full description + runbook_url remain on the PD incident; we deliberately
    # do NOT use the default.message template, which dumps all labels/annotations.
    summary = "[{{ .CommonLabels.severity }}] {{ .CommonLabels.alertname }}: {{ .CommonAnnotations.summary }}"
    # Resolved events are sent by default (disable_resolve_message defaults to
    # false), so PD incidents auto-resolve when the alert clears.
  }
}

# Non-paging contact point (#559). Reuses the SAME PagerDuty Events API v2
# integration key as the paging contact point, but sends PD severity=warning.
# The PD service "Grafana Alerts - Platform Infrastructure" is configured for
# severity-based urgency, so warning/info => LOW urgency => notified to Slack
# (#mzla-pages) via the existing PagerDuty->Slack integration, with no phone
# page. Used by the severity=warning and severity=ticket routes below.
resource "grafana_contact_point" "pagerduty_platform_infra_low" {
  name = "pagerduty-platform-infra-low"

  disable_provenance = true

  pagerduty {
    integration_key = local.pagerduty_routing_key
    severity        = "warning"
    class           = "grafana-alert"
    component       = "platform-infra"
    # Concise one-liner for the PD incident title / Slack (#mzla-pages). The
    # full description + runbook_url remain on the PD incident; we deliberately
    # do NOT use the default.message template, which dumps all labels/annotations.
    summary = "[{{ .CommonLabels.severity }}] {{ .CommonLabels.alertname }}: {{ .CommonAnnotations.summary }}"
  }
}

# NOTE: grafana_notification_policy is a per-org SINGLETON managing the root
# tree. It MUST be `terraform import`ed before the first apply, otherwise a
# clean "create" plan silently overwrites any UI-managed routing (and revert
# does not restore it). See the plan's Blocker B3 / Task 6 Step 1:
#   terraform import grafana_notification_policy.root "policy"
# Reproduce any imported UI child routes ABOVE the PagerDuty route below, and
# set contact_point to the actual live default observed from the import.
resource "grafana_notification_policy" "root" {
  # Provisioned, so read-only in the UI (platform-infrastructure#1430). One-way:
  # Grafana won't make it editable again, so a plain revert won't apply.

  # Match the live root ordering ([grafana_folder, alertname]) and default
  # receiver exactly, so the apply only ADDS the PagerDuty child route below.
  # Snapshot 2026-06-16: root = grafana-default-email, no child routes.
  group_by      = ["grafana_folder", "alertname"]
  contact_point = "grafana-default-email"

  group_wait      = "30s"
  group_interval  = "5m"
  repeat_interval = "4h"

  # Every service=accounts alert on tb-stage and tb-dev (today only alerting-accounts-celery.tf).
  # Above the severity routes so warning doesn't reach PagerDuty. tb-stage goes to Slack only, and is
  # muted until var.accounts_stage_slack_enabled. tb-dev is always muted. Muted routes set no contact
  # point; they inherit the root's. tb-prod falls through to the severity routes: page -> PagerDuty,
  # warning -> low-urgency PagerDuty; both post to Slack through the PagerDuty integration.
  policy {
    contact_point   = var.accounts_stage_slack_enabled ? grafana_contact_point.slack_accounts_stage[0].name : null
    mute_timings    = var.accounts_stage_slack_enabled ? null : [grafana_mute_timing.accounts_always.name]
    group_by        = ["alertname"]
    continue        = false
    repeat_interval = "24h"

    matcher {
      label = "service"
      match = "="
      value = "accounts"
    }
    matcher {
      label = "cluster"
      match = "="
      value = local.accounts_celery_envs.Stage.cluster
    }
  }

  policy {
    mute_timings = [grafana_mute_timing.accounts_always.name]
    group_by     = ["alertname"]
    continue     = false

    matcher {
      label = "service"
      match = "="
      value = "accounts"
    }
    matcher {
      label = "cluster"
      match = "="
      value = local.accounts_celery_envs.Dev.cluster
    }
  }

  # Per-app route for ArgoCDApplicationDegraded. MUST stay ABOVE the generic
  # paging route below: routes are evaluated in order and this alert carries
  # severity=page, so the generic route would otherwise group all degraded apps
  # into one incident. Grouping by `name` (the per-app label from `sum by (name)`)
  # yields one PagerDuty incident per degraded app, each auto-resolving on its
  # own, with the app name in the title via {{ $labels.name }}.
  policy {
    contact_point = grafana_contact_point.pagerduty_platform_infra.name
    group_by      = ["alertname", "name"]
    continue      = false

    matcher {
      label = "alertname"
      match = "="
      value = "ArgoCDApplicationDegraded"
    }
  }

  # Must stay above the generic severity routes, or these alerts group by alertname only.
  policy {
    contact_point = grafana_contact_point.pagerduty_platform_infra_low.name
    group_by      = ["alertname", "cluster", "namespace", "workload", "container"]
    continue      = false

    matcher {
      label = "alert_group"
      match = "="
      value = local.prod_container_group
    }

    policy {
      contact_point = grafana_contact_point.pagerduty_platform_infra.name
      group_by      = ["alertname", "cluster", "namespace", "workload", "container"]
      continue      = false

      matcher {
        label = "severity"
        match = "=~"
        value = "page|critical"
      }
    }
  }

  # Public resolver DNS checks (alerting-public-dns.tf, PE-Routing#40). Above the severity
  # routes so a severity change can never page: these go to low-urgency PagerDuty only. One
  # incident per resolver and name. Support Slack has no contact point yet. When it does, add
  # a sibling policy directly above this one with the same matcher and group_by, that contact
  # point and continue = true (a matching child would replace this route's receiver, not add
  # to it).
  policy {
    contact_point = grafana_contact_point.pagerduty_platform_infra_low.name
    group_by      = ["alertname", "resolver", "module"]
    continue      = false

    matcher {
      label = "service"
      match = "="
      value = "thundermail-dns"
    }
  }

  policy {
    contact_point = grafana_contact_point.pagerduty_platform_infra.name
    group_by      = ["alertname"]
    continue      = false

    # Grafana auto-anchors regex matchers to ^(?:...)$ -- this matches EXACTLY
    # "page" or "critical", not substrings. Do NOT "fix" this to .*page.*
    matcher {
      label = "severity"
      match = "=~"
      value = "page|critical"
    }
  }

  # Non-paging routes (#559): severity=warning and severity=ticket -> the
  # low-urgency PagerDuty contact point -> low-urgency PD incident -> Slack
  # (#mzla-pages) via the PagerDuty->Slack integration. No phone page.
  policy {
    contact_point = grafana_contact_point.pagerduty_platform_infra_low.name
    group_by      = ["alertname"]
    continue      = false

    matcher {
      label = "severity"
      match = "="
      value = "warning"
    }
  }

  policy {
    contact_point = grafana_contact_point.pagerduty_platform_infra_low.name
    group_by      = ["alertname"]
    continue      = false

    matcher {
      label = "severity"
      match = "="
      value = "ticket"
    }
  }

  # Deadman heartbeat (#560). The deadman-heartbeat rule (terraform/deadman.tf)
  # carries label deadman=true and fires continuously while the alerting stack
  # is healthy. This sibling route delivers each heartbeat to the deadman-ingest
  # webhook contact point, which POSTs to the off-cluster AWS watcher. Tight
  # timers so a ping lands well inside the watcher staleness window.
  #
  # NOTE: Grafana's unified alerting enforces a group_interval/repeat_interval
  # floor and coerces sub-floor values; the EFFECTIVE ping cadence (likely ~1m)
  # is the input to the watcher's STALENESS_SECONDS (set well ABOVE it). Confirm
  # the accepted minimums at apply time.
  policy {
    contact_point = grafana_contact_point.deadman_ingest.name
    group_by      = ["alertname"]
    continue      = false

    group_wait      = "0s"
    group_interval  = "1m"
    repeat_interval = "1m"

    matcher {
      label = "deadman"
      match = "="
      value = "true"
    }
  }
}
