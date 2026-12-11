# Kubernetes dashboards
resource "grafana_dashboard" "k8s_cluster_overview" {
  folder      = grafana_folder.kubernetes.id
  config_json = file("${path.module}/dashboards/kubernetes/cluster-overview.json")
}

resource "grafana_dashboard" "k8s_namespace_breakdown" {
  folder      = grafana_folder.kubernetes.id
  config_json = file("${path.module}/dashboards/kubernetes/namespace-breakdown.json")
}

resource "grafana_dashboard" "k8s_pod_container_resources" {
  folder      = grafana_folder.kubernetes.id
  config_json = file("${path.module}/dashboards/kubernetes/pod-container-resources.json")
}

resource "grafana_dashboard" "k8s_persistent_volumes" {
  folder      = grafana_folder.kubernetes.id
  config_json = file("${path.module}/dashboards/kubernetes/persistent-volumes.json")
}

resource "grafana_dashboard" "k8s_coredns" {
  folder      = grafana_folder.kubernetes.id
  config_json = file("${path.module}/dashboards/kubernetes/coredns.json")
}

# VictoriaMetrics dashboards
resource "grafana_dashboard" "vm_cluster_overview" {
  folder      = grafana_folder.victoriametrics.id
  config_json = file("${path.module}/dashboards/victoriametrics/cluster-overview.json")
}

resource "grafana_dashboard" "vm_vmagent" {
  folder      = grafana_folder.victoriametrics.id
  config_json = file("${path.module}/dashboards/victoriametrics/vmagent.json")
}

resource "grafana_dashboard" "vm_victorialogs" {
  folder      = grafana_folder.victoriametrics.id
  config_json = file("${path.module}/dashboards/victoriametrics/victorialogs.json")
}

# Traefik dashboards
resource "grafana_dashboard" "traefik_overview" {
  folder      = grafana_folder.traefik.id
  config_json = file("${path.module}/dashboards/traefik/traefik-overview.json")
}

# ArgoCD dashboards
resource "grafana_dashboard" "argocd_application_overview" {
  folder      = grafana_folder.argocd.id
  config_json = file("${path.module}/dashboards/argocd/application-overview.json")
}

resource "grafana_dashboard" "argocd_operational_overview" {
  folder      = grafana_folder.argocd.id
  config_json = file("${path.module}/dashboards/argocd/operational-overview.json")
}

# Teleport dashboards
resource "grafana_dashboard" "teleport_sessions_connections" {
  folder      = grafana_folder.teleport.id
  config_json = file("${path.module}/dashboards/teleport/sessions-connections.json")
}

resource "grafana_dashboard" "teleport_backend_audit" {
  folder      = grafana_folder.teleport.id
  config_json = file("${path.module}/dashboards/teleport/backend-audit.json")
}

# Keycloak dashboards
resource "grafana_dashboard" "keycloak_overview" {
  folder      = grafana_folder.keycloak.id
  config_json = file("${path.module}/dashboards/keycloak/keycloak-overview.json")
}

# Core Services dashboards
resource "grafana_dashboard" "external_secrets_operator" {
  folder      = grafana_folder.core_services.id
  config_json = file("${path.module}/dashboards/core-services/external-secrets-operator.json")
}

resource "grafana_dashboard" "external_dns" {
  folder      = grafana_folder.core_services.id
  config_json = file("${path.module}/dashboards/core-services/external-dns.json")
}

resource "grafana_dashboard" "cert_manager" {
  folder      = grafana_folder.core_services.id
  config_json = file("${path.module}/dashboards/core-services/cert-manager.json")
}

resource "grafana_dashboard" "aws_load_balancer_controller" {
  folder      = grafana_folder.core_services.id
  config_json = file("${path.module}/dashboards/core-services/aws-load-balancer-controller.json")
}

resource "grafana_dashboard" "bamboohr_cal_sync" {
  folder      = grafana_folder.core_services.id
  config_json = file("${path.module}/dashboards/core-services/bamboohr-cal-sync.json")
}

# BambooHR-fed HR services on mzla-workloads (platform-infrastructure #1209).
# Alert rules for both live in alerting-bamboohr-services.tf.
resource "grafana_dashboard" "bamboohr_anniversary_mailer" {
  folder      = grafana_folder.core_services.id
  config_json = file("${path.module}/dashboards/core-services/bamboohr-anniversary-mailer.json")
}

resource "grafana_dashboard" "bamboohr_coursera_inviter" {
  folder      = grafana_folder.core_services.id
  config_json = file("${path.module}/dashboards/core-services/bamboohr-coursera-inviter.json")
}

resource "grafana_dashboard" "thundermail_ticket_spike_monitor" {
  folder      = grafana_folder.core_services.id
  config_json = file("${path.module}/dashboards/core-services/thundermail-ticket-spike-monitor.json")
}

# Bitergia dashboards
resource "grafana_dashboard" "bitergia_infrastructure" {
  folder      = grafana_folder.bitergia.id
  config_json = file("${path.module}/dashboards/bitergia/infrastructure.json")
}

# Twenty dashboards
resource "grafana_dashboard" "twenty_overview" {
  folder      = grafana_folder.twenty.id
  config_json = file("${path.module}/dashboards/twenty/overview.json")
}

# Discourse dashboards
resource "grafana_dashboard" "discourse_overview" {
  folder      = grafana_folder.discourse.id
  config_json = file("${path.module}/dashboards/discourse/overview.json")
}

# Appointment dashboards
#
# First dashboard in this repo that queries CloudWatch rather than VictoriaMetrics,
# and the first loaded with templatefile() rather than file(). Two values have to come
# from Terraform rather than be hand-copied into the JSON:
#
#   - cloudwatch_tb_dev_uid: grafana_data_source.cloudwatch_tb_dev does not set uid, so
#     the UID is server-assigned. Hardcoding it would mean a wrong character produces a
#     clean apply and six panels reading "Datasource ... was not found". The other
#     dashboards' P4169E866C3094E38 literal is not a precedent — that datasource is
#     pre-existing and unmanaged, this one is a managed resource with a computed .uid.
#   - appointment_distribution_id: seeds both the default value and the filter regex of
#     the Distribution picker, so the dashboard opens on the appointment distribution
#     (matching what the alert rules query) instead of whichever distribution the
#     dimension_values query happens to sort first. Empty leaves the picker unfiltered.
#
# Region is overridden to us-east-1 per query — see the header comment in
# alerting-appointment-edge.tf for why there is no separate us-east-1 datasource.
resource "grafana_dashboard" "appointment_cloudfront_edge" {
  folder = grafana_folder.appointment.id
  config_json = templatefile("${path.module}/dashboards/appointment/cloudfront-edge.json.tftpl", {
    cloudwatch_tb_dev_uid       = grafana_data_source.cloudwatch_tb_dev.uid
    appointment_distribution_id = var.appointment_distribution_id
  })
}

# Overview across tb-dev, tb-stage and tb-prod. Grafana-side $env picks the cluster and,
# through the hidden $cw datasource variable, the cross-account CloudWatch datasource, so
# no CloudWatch uid is templated in. VictoriaLogs is Helm-provisioned with its own uid.
# mzla-tb-stage-grafana-cloudwatch grants cloudwatch:GetMetricData and ListMetrics
# today, so the tb-stage ALB and CloudFront rows load. thundermail_stage_metrics_iam_granted
# predates that grant and only gates the Thundermail stage NLB rule.
resource "grafana_dashboard" "appointment_overview" {
  folder = grafana_folder.appointment.id
  config_json = templatefile("${path.module}/dashboards/appointment/overview.json.tftpl", {
    victorialogs_uid                  = data.grafana_data_source.victorialogs.uid
    appointment_distribution_id       = var.appointment_distribution_id
    appointment_stage_distribution_id = var.appointment_stage_distribution_id
  })
}

# Send dashboards
#
# Same shape as the appointment dashboard above (see its header for why the datasource
# uid and the distribution id are templated in). Two differences, both because Send's
# edge is fully live where appointment's was not: the CacheHitRate/OriginLatency panels
# read real data from day one (the MonitoringSubscription shipped with #895), and there
# is an extra Synthetic health row driven by the live #1052 Route53 health check.
resource "grafana_dashboard" "send_cloudfront_edge" {
  folder = grafana_folder.send.id
  config_json = templatefile("${path.module}/dashboards/send/cloudfront-edge.json.tftpl", {
    cloudwatch_tb_dev_uid = grafana_data_source.cloudwatch_tb_dev.uid
    send_distribution_id  = var.send_distribution_id
    send_health_check_id  = var.send_health_check_id
  })
}

resource "grafana_dashboard" "thundermail_stalwart_stage" {
  folder = grafana_folder.thundermail.id
  config_json = templatefile("${path.module}/dashboards/thundermail/stalwart-stage.json.tftpl", {
    cloudwatch_tb_stage_uid          = grafana_data_source.cloudwatch_tb_stage.uid
    thundermail_stage_nlb_arn_suffix = var.thundermail_stage_nlb_arn_suffix
  })
}

# Cutover dashboard, first built in the UI and exported here. file() rather than
# templatefile(): the JSON carries Grafana-side ${env}/${cw}/${nlb} variables.
# overwrite adopts the existing UI copy (same uid) on first apply.
resource "grafana_dashboard" "thundermail_migration_cutover" {
  folder      = grafana_folder.thundermail.id
  config_json = file("${path.module}/dashboards/thundermail/migration-cutover.json")
  overwrite   = true
}

# Public resolver DNS checks (PE-Routing#40): blackbox-exporter on mzla-eks-shared01,
# job="public-dns". file() like the Legacy Services dashboard below: the JSON carries the
# VictoriaMetrics datasource UID and Grafana-side ${resolver}, nothing for Terraform to fill in.
resource "grafana_dashboard" "thundermail_public_dns" {
  folder      = grafana_folder.thundermail.id
  config_json = file("${path.module}/dashboards/thundermail/public-dns.json")
}

# Legacy Services dashboards
#
# Accounts is the first tenant of this folder; see the header comment on
# grafana_folder.legacy_services in folders.tf. This dashboard queries VictoriaMetrics
# via the same pre-existing, unmanaged datasource UID used elsewhere in this repo
# (P4169E866C3094E38), so it follows the discourse/kubernetes/victoriametrics precedent
# of file() rather than the appointment/send templatefile() pattern (there is nothing here
# that needs Terraform-side templating). The source JSON shipped with zero datasource
# keys; they were injected into every panel and target when this file was copied in.
resource "grafana_dashboard" "accounts_celery_flower" {
  folder      = grafana_folder.legacy_services.id
  config_json = file("${path.module}/dashboards/legacy-services/accounts-celery-flower.json")
}

# AMO dashboards (thunderbird/addons-server#405)
#
# Same templatefile() shape as the appointment/send dashboards above: cloudwatch_tb_legacy
# does not set uid, so it is server-assigned and must be templated in, not hardcoded.
# Every ALB/EC2/CloudFront id below is pinned directly in the dashboard JSON rather than
# passed as a variable, unlike appointment/send's distribution-id pattern -- unlike those,
# nothing here is pending Pulumi work that could change an id, so there is no "escape
# hatch" for a variable layer to provide. See alerting-amo-edge.tf for the same choice on
# the alert-rule side.
resource "grafana_dashboard" "amo_overview" {
  folder = grafana_folder.amo.id
  config_json = templatefile("${path.module}/dashboards/amo/overview.json.tftpl", {
    cloudwatch_tb_legacy_uid = grafana_data_source.cloudwatch_tb_legacy.uid
  })
}
