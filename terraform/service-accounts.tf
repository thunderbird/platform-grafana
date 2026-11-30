# Read-only service account for AI tooling (grafana/mcp-grafana), issue #69.
#
# Only the account is managed here. Its token is minted out-of-band so the secret never
# lands in Terraform state, and is not stored via aws_secretsmanager_secret because the
# Atlantis task role can only read mzla/shared-services/grafana-terraform* -- a managed
# secret here would fail every subsequent Atlantis plan with AccessDenied.
#
# Viewer is enough for the read tools (dashboard search/read, datasource list + query,
# alert rule read). The MCP server also runs with --disable-write; anything it wrote to a
# Terraform-owned dashboard or alert would be reverted on the next apply regardless.
#
# Rollback / revoke: delete this resource. Deleting a service account deletes its tokens.
resource "grafana_service_account" "mcp_readonly" {
  name        = "mcp-readonly"
  role        = "Viewer"
  is_disabled = false
}

output "mcp_readonly_service_account_id" {
  description = "ID of the mcp-readonly service account; mint tokens against /api/serviceaccounts/<id>/tokens."
  value       = grafana_service_account.mcp_readonly.id
}
