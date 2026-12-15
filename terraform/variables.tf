variable "grafana_url" {
  description = "Grafana instance URL"
  type        = string
}

variable "prometheus_datasource_uid" {
  description = "UID of the VictoriaMetrics (Prometheus) datasource in Grafana"
  type        = string
}

# --- Appointment CloudFront edge (platform-infrastructure #826) -----------------
# The distribution, health check and IAM grant below are produced by the Pulumi half of
# #826 and do not exist yet. The alert rule groups in alerting-appointment-edge.tf are
# count-gated on the ID/ARN variables being non-empty, so until they are filled in no
# rule is created and nothing can fire NoData/Error against a resource that does not
# exist. appointment_origin_cert_arn is the exception in origin: it pins the existing
# *.main.dev-thundermail.com wildcard. All four are set together in one follow-up PR;
# see the checklist in that file's header.

variable "appointment_distribution_id" {
  description = "CloudFront distribution ID for the tb-dev appointment edge (created by platform-infrastructure PR #844). Also seeds the Distribution picker's default and filter regex on the cloudfront-edge dashboard. Empty string disables the CloudFront and viewer-cert rule groups."
  type        = string
  default     = ""
}

variable "appointment_health_check_id" {
  description = "Route53 health check ID for https://appointment.main.dev-thundermail.com/ (created by the Pulumi half of platform-infrastructure #826). Empty string disables the synthetic-check rule group; the dashboard's two Route53 panels still render, on an empty series."
  type        = string
  default     = ""
}

variable "appointment_origin_cert_arn" {
  description = "Full ACM ARN of the certificate on the DEDICATED CloudFront ORIGIN Ingress (eu-central-1, appointment-origin-main, host appointment-origin.main.dev-thundermail.com). This is the certificate in the CloudFront -> ALB TLS path: the Pulumi-managed *.main.dev-thundermail.com wildcard (platform-infrastructure #1453), shared with send_origin_cert_arn. Empty string disables the origin-ALB cert-expiry rule group; a guessed value would query a non-existent dimension and, given no_data_state = \"Alerting\", fire permanently, so absent is preferred to wrong."
  type        = string
  default     = ""
}

variable "appointment_metrics_iam_granted" {
  description = "Whether the cross-account role mzla-tb-dev-grafana-cloudwatch has been granted cloudwatch:GetMetricData and cloudwatch:ListMetrics (Pulumi half of platform-infrastructure #826). While false, the appointment edge rules use exec_err_state = \"OK\" so the guaranteed AccessDenied does not notify Slack every interval. Set to true in the same follow-up PR that fills in the IDs, so that from then on an AccessDenied is surfaced as a real failure instead of read as healthy."
  type        = bool
  default     = false
}

# --- Send CloudFront edge (platform-infrastructure #1043) -----------------------
# Unlike appointment's, every Send edge resource below EXISTS TODAY. The distribution
# (E1O1C4QY9LB2MO), its MonitoringSubscription, both certificates and the Route53
# health check shipped with platform-infrastructure #895 / #1052 / #1453 / #1489, and
# the cross-account Grafana CloudWatch grant is live (#951, extended by #1048). So these are pinned in
# terraform.tfvars from the start rather than left empty for a follow-up PR, and the
# metrics-IAM flag defaults true. The variables are kept (rather than inlining the ids)
# only so an id going stale disables its group via count instead of firing NoData on a
# dead dimension — the same discipline alerting-appointment-edge.tf documents at length;
# that header is normative for the shared rationale and is not restated here.
variable "send_distribution_id" {
  description = "CloudFront distribution ID for the tb-dev Send edge (E1O1C4QY9LB2MO, platform-infrastructure #895). Also seeds the Distribution picker's default and filter regex on the send cloudfront-edge dashboard. Empty string disables the CloudFront, origin-latency and viewer-cert rule groups."
  type        = string
  default     = ""
}

variable "send_health_check_id" {
  description = "Route53 health check ID for https://send.main.dev-thundermail.com/api/health (da628e81-e6ef-41fc-baa1-e48009de8682, HTTPS_STR_MATCH on \"API is alive\", platform-infrastructure #1052). Empty string disables the synthetic-check rule group."
  type        = string
  default     = ""
}

variable "send_viewer_cert_arn" {
  description = "Full ACM ARN of the us-east-1 CloudFront VIEWER certificate for send.main.dev-thundermail.com. Gates the viewer-cert expiry rule group on its own pin rather than on send_distribution_id: emptying the distribution pin (the documented escape hatch for a stale distribution) must not silently take cert-expiry monitoring with it. Empty string disables that group; a guessed ARN would query a non-existent dimension and, with no_data_state = \"Alerting\", fire permanently, so absent is preferred to wrong."
  type        = string
  default     = ""
}

variable "send_origin_cert_arn" {
  description = "Full ACM ARN of the certificate on the DEDICATED CloudFront ORIGIN Ingress (eu-central-1, send-origin-main, host send-origin.main.dev-thundermail.com). This is the certificate in the CloudFront -> ALB TLS path: the Pulumi-managed *.main.dev-thundermail.com wildcard (platform-infrastructure #1453), shared with appointment_origin_cert_arn. Empty string disables the origin-ALB cert-expiry rule group."
  type        = string
  default     = ""
}

variable "send_metrics_iam_granted" {
  description = "Whether the cross-account role mzla-tb-dev-grafana-cloudwatch can read CloudWatch metrics in 718959508124. Pinned true for tb-dev in terraform.tfvars (granted by https://github.com/thunderbird/platform-infrastructure/issues/951, extended by https://github.com/thunderbird/platform-infrastructure/pull/1048), which lets the edge rules use exec_err_state = \"Error\" so an AccessDenied is a real failure. Defaults false so any other environment must opt in per-environment rather than inherit a grant it may not have."
  type        = bool
  default     = false
}

# --- AMO production edge (thunderbird/addons-server#394) ------------------------
variable "amo_metrics_iam_granted" {
  description = "Whether the cross-account role mzla-tb-legacy-grafana-cloudwatch (768512802988) exists and grants cloudwatch:GetMetricData/ListMetrics. That role does not exist yet -- see the comment on grafana_data_source.cloudwatch_tb_legacy in datasources.tf for the exact IAM to create, posted in thunderbird/addons-server#394 for Matthew's go. While false, alerting-amo-edge.tf reads every AccessDenied as exec_err_state = \"OK\" instead of notifying Slack every interval. Flip to true in the follow-up PR once the role is created."
  type        = bool
  default     = false
}

variable "thundermail_stage_nlb_arn_suffix" {
  description = "CloudWatch LoadBalancer dimension of the tb-stage Stalwart NLB (the ARN suffix net/stalwart-nginx-thundermail/<id>; thundermail-deploy overlays/tb-stage-thundermail/nginx/service.yaml names it stalwart-nginx-thundermail). Seeds the NLB panels on the Thundermail stage dashboard and the thundermail-stage-nlb rule group. Empty string disables that group; the id changes if the Service is recreated, so re-read it with aws elbv2 describe-load-balancers in 539160020475."
  type        = string
  default     = ""
}

variable "thundermail_stage_metrics_iam_granted" {
  description = "Whether the cross-account role mzla-tb-stage-grafana-cloudwatch (539160020475) grants cloudwatch:GetMetricData and ListMetrics. As of platform-infrastructure #1545 it only grants CloudWatch Logs (enable_metrics is unset for mzla-tb-stage), so every AWS/NetworkELB query through cloudwatch_tb_stage returns AccessDenied. While false the NLB rule reads that as exec_err_state = \"OK\" instead of notifying Slack every interval; flip to true in the PR that follows the Pulumi grant."
  type        = bool
  default     = false
}

variable "accounts_stage_slack_enabled" {
  description = "Send Accounts tb-stage alerts to Slack. Needs the Secrets Manager secret mzla/shared-services/grafana-terraform-slack-webhook (JSON key url, a Slack incoming webhook) and accounts_stage_slack_channel. While false, tb-stage Accounts alerts are muted, the same as tb-dev."
  type        = bool
  default     = false
}

variable "accounts_stage_slack_channel" {
  description = "Slack channel for Accounts tb-stage alerts. Required when accounts_stage_slack_enabled is true. A Slack app incoming webhook posts to the channel it was created for, so create the webhook for this channel."
  type        = string
  default     = ""

  validation {
    condition     = !var.accounts_stage_slack_enabled || var.accounts_stage_slack_channel != ""
    error_message = "Set accounts_stage_slack_channel when accounts_stage_slack_enabled is true."
  }
}

variable "accounts_celery_alerts_enabled" {
  description = "Unpauses the accounts-prod-celery-logs rules in alerting-accounts-prod.tf, except AccountsProdCeleryDefaultQueueStalled, which reads Celery's own task lines and is always on. Leave false until the tb-prod Accounts image that logs [celery-queue-wait] and [celery-queue-depth] (https://github.com/thunderbird/thunderbird-accounts/pull/1530) is deployed and its baseline waits are known, and set it back to false before rolling that image back. While false the rules exist but are not evaluated."
  type        = bool
  default     = false
}
