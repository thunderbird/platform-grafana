# tb-prod platform rules on mzla-eks-tb-prod01 (platform-infrastructure#1936, Phase 1).
#
# Most rules copy the shared01 ones in alerting-catalog-paging.tf, with tb-prod severities: the
# metrics deadman, PV under 5% free and a crash loop with no replica left page; the rest are warnings.
#
# The page and warning routes group by alertname only, and PagerDuty titles use
# CommonAnnotations.summary, which is empty when two instances disagree. Summaries therefore carry
# no labels; the description names the pod, workload or certificate.
#
# Rules whose healthy result is empty keep no_data_state OK. Missing tb-prod metrics are caught by
# KubeMetricsAbsentTbProd, and missing kube-state-metrics by ThundermailProdDeploymentUnavailable,
# AccountsProdDeploymentUnavailable and KeycloakCustomerWorkloadUnavailable (no_data_state
# Alerting) and KubeContainerMetricsMissingProd.

locals {
  tb_prod_runbook    = "https://github.com/thunderbird/platform-infrastructure/blob/main/docs/runbooks/tb-prod-pages.md"
  tb_prod_cluster    = "mzla-eks-tb-prod01"
  tb_prod_sel        = "cluster=\"${local.tb_prod_cluster}\""
  tb_prod_namespaces = "thundermail|accounts|keycloak-customer"
  tb_prod_ns_sel     = "${local.tb_prod_sel},namespace=~\"${local.tb_prod_namespaces}\""
  # Appointment and Send never page and get no tb-prod rules (platform-infrastructure#1936).
  tb_prod_platform_sel = "${local.tb_prod_sel},namespace!~\"appointment|send\""

  # One series per pod in CrashLoopBackOff in the last 10m, with its controlling Deployment,
  # StatefulSet or Job as `workload`. ReplicaSet names lose their hash suffix.
  tb_prod_crashlooping = { for k, ns in { all = local.tb_prod_namespaces, thundermail = "thundermail" } : k =>
    "(max by (namespace, pod) (max_over_time(kube_pod_container_status_waiting_reason{${local.tb_prod_sel},namespace=~\"${ns}\",reason=\"CrashLoopBackOff\"}[10m]) == 1) * on (namespace, pod) group_left (workload) max by (namespace, pod, workload) (label_replace(kube_pod_owner{${local.tb_prod_sel},namespace=~\"${ns}\",owner_kind=\"ReplicaSet\",owner_is_controller=\"true\"}, \"workload\", \"$1\", \"owner_name\", \"(.+)-[a-z0-9]+\") or label_replace(kube_pod_owner{${local.tb_prod_sel},namespace=~\"${ns}\",owner_kind=~\"StatefulSet|Job\",owner_is_controller=\"true\"}, \"workload\", \"$1\", \"owner_name\", \"(.+)\")))"
  }
  # Workloads with no available replica at any point in the last 10m. The minimum stops a pod that
  # passes readiness between crashes from resetting the for timer, as it can for the 5m replica
  # rules. accounts-flower (warning only in alerting-accounts-celery.tf) and accounts-celery-low
  # (telemetry tasks only) are left out, so their crash loops do not page here.
  tb_prod_unavailable = "(min by (namespace, workload) (label_replace(min_over_time(kube_deployment_status_replicas_available{${local.tb_prod_ns_sel},deployment!~\"accounts-flower|accounts-celery-low\"}[10m]), \"workload\", \"$1\", \"deployment\", \"(.+)\") or label_replace(min_over_time(kube_statefulset_status_replicas_available{${local.tb_prod_ns_sel}}[10m]), \"workload\", \"$1\", \"statefulset\", \"(.+)\")) == 0)"

  tb_prod_crash_where = "Pod {{ $labels.pod }} (workload {{ $labels.workload }}, namespace {{ $labels.namespace }}) on ${local.tb_prod_cluster}"
  tb_prod_crash_check = "Run `kubectl -n {{ $labels.namespace }} describe pod {{ $labels.pod }}` and `kubectl -n {{ $labels.namespace }} logs {{ $labels.pod }} --previous`. If a rollout started it, roll back."

  # Every expression returns a value above 0 when the rule should fire.
  tb_prod_platform_rules = {
    KubeMetricsAbsentTbProd = {
      severity = "page"
      service  = "kubernetes"
      expr     = "absent(up{${local.tb_prod_sel},job=\"kubelet\"})"
      for      = "10m"
      no_data  = "OK"
      summary  = "No metrics from tb-prod"
      detail   = "VictoriaMetrics has had no kubelet `up` series from ${local.tb_prod_cluster} for 10 to 15 minutes. Either the cluster is down or its vmagent has stopped remote-writing. This is the likely root cause of any Thundermail, Accounts or Keycloak-customer replica or scrape pages firing alongside it (they page on missing data), and the rate-based tb-prod rules cannot fire until it clears. Check the tb-prod vmagent pods in namespace monitoring and their remote-write errors, then the cluster itself (nodes, API server). Check mail.thundermail.com, accounts.tb.pro and auth.tb.pro by hand while this fires."
    }
    KubeNodeNotReadyTbProd = {
      severity = "warning"
      service  = "kubernetes"
      expr     = "count(kube_node_status_condition{${local.tb_prod_sel},condition=\"Ready\",status=\"true\"} == 0 and on (node) kube_node_spec_unschedulable{${local.tb_prod_sel}} == 0) or vector(0)"
      for      = "10m"
      no_data  = "OK"
      summary  = "A tb-prod node has been NotReady for 10 minutes"
      detail   = "{{ printf \"%.0f\" $values.B.Value }} node(s) on ${local.tb_prod_cluster} have been NotReady and not cordoned for 10 minutes. Pods on them are being evicted. The replica rules page if a Thundermail, Accounts or Keycloak-customer workload loses all replicas. Check `kubectl get nodes` and the EC2 instance status."
    }
    KubeletDownTbProd = {
      severity = "warning"
      service  = "kubernetes"
      expr     = "count(kube_node_info{${local.tb_prod_sel}} unless on (node) label_replace(up{${local.tb_prod_sel},job=\"kubelet\",metrics_path=\"/metrics\"} == 1, \"node\", \"$1\", \"instance\", \"(.+)\")) or vector(0)"
      for      = "10m"
      no_data  = "OK"
      summary  = "A tb-prod node has had no live kubelet scrape for 10 minutes"
      detail   = "{{ printf \"%.0f\" $values.B.Value }} node(s) on ${local.tb_prod_cluster} have had no kubelet scrape target up for 10 minutes, so PV usage on them is not reported and KubePersistentVolumeFillingUpTbProd cannot fire for their volumes. Check `kubectl get nodes`, the node's kubelet, and the tb-prod vmagent in namespace monitoring."
    }
    KubePersistentVolumeFillingUpTbProd = {
      severity = "page"
      service  = "kubernetes"
      expr     = "(min by (namespace, persistentvolumeclaim) (kubelet_volume_stats_available_bytes{${local.tb_prod_platform_sel}} / kubelet_volume_stats_capacity_bytes{${local.tb_prod_platform_sel}}) < bool 0.05) * on (namespace, persistentvolumeclaim) (max by (namespace, persistentvolumeclaim) (kubelet_volume_stats_used_bytes{${local.tb_prod_platform_sel}}) > bool 0)"
      for      = "5m"
      no_data  = "OK"
      summary  = "A tb-prod PersistentVolume is under 5% free"
      detail   = "PersistentVolumeClaim {{ $labels.namespace }}/{{ $labels.persistentvolumeclaim }} on ${local.tb_prod_cluster} has had less than 5% free space for 5 minutes, so writes will fail soon. Expand the PVC or free space; `kubectl -n {{ $labels.namespace }} get pvc {{ $labels.persistentvolumeclaim }}` shows its size and storage class."
    }
    KubePodCrashLoopingUnavailableTbProd = {
      severity = "page"
      service  = "kubernetes"
      expr     = "${local.tb_prod_crashlooping.all} and on (namespace, workload) ${local.tb_prod_unavailable}"
      for      = "15m"
      no_data  = "OK"
      summary  = "A Thundermail, Accounts or Keycloak-customer pod on tb-prod is crash looping with no replica available"
      detail   = "${local.tb_prod_crash_where} has kept going into CrashLoopBackOff for 15 minutes, and its workload has had no available replica at some point in the last 10 minutes, so the service is down or flapping. The workload's replica rule may have paged already. ${local.tb_prod_crash_check}"
    }
    KubePodCrashLoopingTbProd = {
      # Accounts and Keycloak-customer get this from KubeContainerCrashLoopingProd, which excludes
      # the thundermail namespace.
      severity = "warning"
      service  = "kubernetes"
      expr     = "${local.tb_prod_crashlooping.thundermail} unless on (namespace, workload) ${local.tb_prod_unavailable}"
      for      = "15m"
      no_data  = "OK"
      summary  = "A Thundermail pod on tb-prod is crash looping"
      detail   = "${local.tb_prod_crash_where} has kept going into CrashLoopBackOff for 15 minutes. Another replica has stayed available, or it belongs to a Job. ${local.tb_prod_crash_check}"
    }
    CertManagerCertificateNotReadyTbProd = {
      severity = "warning"
      service  = "cert-manager"
      expr     = "max by (namespace, name) (certmanager_certificate_ready_status{${local.tb_prod_platform_sel},condition=\"True\"}) == bool 0"
      for      = "1h"
      no_data  = "OK"
      summary  = "A cert-manager Certificate on tb-prod has not been Ready for 1 hour"
      detail   = "Certificate {{ $labels.namespace }}/{{ $labels.name }} on ${local.tb_prod_cluster} has not been Ready for an hour. Run `kubectl -n {{ $labels.namespace }} describe certificate {{ $labels.name }}` and check its CertificateRequest and the cert-manager logs in namespace cert-manager."
    }
  }

  # ESO metrics are not scraped on tb-prod, so sync errors come from the controller's logs. It
  # retries a failing ExternalSecret about every 7 minutes, so a 20m window always holds one while
  # the error lasts. for = 30m skips a single burst, such as a controller restart.
  # Appointment and Send are excluded (platform-infrastructure#1936).
  tb_prod_eso_logs = "cluster:\"${local.tb_prod_cluster}\" namespace:\"external-secrets\" container:\"external-secrets\" level:error"
}

resource "grafana_rule_group" "tb_prod_platform" {
  name               = "tb-prod-platform"
  folder_uid         = grafana_folder.kubernetes.uid
  interval_seconds   = 60
  disable_provenance = true

  dynamic "rule" {
    for_each = local.tb_prod_platform_rules
    content {
      name           = rule.key
      condition      = "C"
      for            = rule.value.for
      no_data_state  = rule.value.no_data
      exec_err_state = "Error"
      labels = {
        severity = rule.value.severity
        cluster  = local.tb_prod_cluster
        service  = rule.value.service
      }
      annotations = {
        summary     = rule.value.summary
        description = rule.value.detail
        runbook_url = rule.value.severity == "page" ? "${local.tb_prod_runbook}#${lower(rule.key)}" : "https://github.com/thunderbird/platform-infrastructure/issues/1936"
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
            evaluator = { type = "gt", params = [0] }
          }]
        })
      }
    }
  }
}

resource "grafana_rule_group" "tb_prod_platform_logs" {
  name               = "tb-prod-platform-logs"
  folder_uid         = grafana_folder.core_services.uid
  interval_seconds   = 300
  disable_provenance = true

  rule {
    name      = "ExternalSecretSyncErrorsTbProd"
    condition = "C"
    for       = "30m"
    # No error lines is the healthy result.
    no_data_state = "OK"
    # A VictoriaLogs timeout keeps the last state instead of raising a DatasourceError.
    exec_err_state = "KeepLast"
    labels = {
      severity = "warning"
      cluster  = local.tb_prod_cluster
      service  = "external-secrets"
    }
    annotations = {
      summary     = "External Secrets on tb-prod keeps failing to sync"
      description = "The External Secrets controller on ${local.tb_prod_cluster} has logged errors in every 20-minute window for 30 minutes{{ if $labels.es_name }}, for {{ $labels.es_controller }} {{ with $labels.es_namespace }}{{ . }}/{{ end }}{{ $labels.es_name }}{{ end }}. Secrets it manages are not being refreshed; pods keep the old values until they restart. Check `kubectl get externalsecret,clustersecretstore -A`, the controller logs in namespace external-secrets, and the AWS Secrets Manager entries they read. Appointment and Send are not covered."
      runbook_url = "https://github.com/thunderbird/platform-infrastructure/issues/1936"
    }

    data {
      ref_id         = "A"
      datasource_uid = local.victorialogs_ds_uid
      # Grafana copies the model's queryType here; unset, every plan shows a diff.
      query_type = "stats"
      relative_time_range {
        from = 1200
        to   = 0
      }
      model = jsonencode({
        refId         = "A"
        datasource    = { type = "victoriametrics-logs-datasource", uid = local.victorialogs_ds_uid }
        editorMode    = "code"
        expr          = "_time:20m ${local.tb_prod_eso_logs} | unpack_json from message fields (controller, namespace, name) result_prefix \"es_\" | filter -es_namespace:in(\"appointment\", \"send\") | stats by (es_controller, es_namespace, es_name) count() errors"
        queryType     = "stats"
        intervalMs    = 1000
        maxDataPoints = 43200
      })
    }
    data {
      ref_id         = "B"
      datasource_uid = "__expr__"
      relative_time_range {
        from = 1200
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
        from = 1200
        to   = 0
      }
      model = jsonencode({
        refId      = "C"
        type       = "threshold"
        expression = "B"
        datasource = { type = "__expr__", uid = "__expr__" }
        conditions = [{
          evaluator = { type = "gt", params = [0] }
        }]
      })
    }
  }
}
