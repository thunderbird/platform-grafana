# platform-grafana

Terraform-managed Grafana dashboards for [grafana.pi.thunderbird.net](https://grafana.pi.thunderbird.net). Dashboards are provisioned via the Grafana API using the [Grafana Terraform provider](https://registry.terraform.io/providers/grafana/grafana/latest).

## Repo Structure

```text
platform-grafana/
├── .github/CODEOWNERS
├── terraform/
│   ├── main.tf                 # Provider config (Grafana + AWS), S3 backend
│   ├── variables.tf            # Input variables
│   ├── terraform.tfvars        # Grafana URL, datasource UID
│   ├── folders.tf              # Grafana folders
│   ├── dashboards.tf           # Dashboard resources
│   └── dashboards/             # Dashboard JSON files
│       ├── kubernetes/          # Cluster, namespace, pods, PVs, CoreDNS
│       ├── victoriametrics/     # VMCluster, VMAgent, VictoriaLogs
│       ├── traefik/             # Request rate, latency, status codes
│       ├── argocd/              # App sync/health, operational metrics
│       ├── teleport/            # Sessions, backend/audit
│       ├── keycloak/            # Login rates, sessions, JVM
│       ├── core-services/       # ESO, external-dns, cert-manager, AWS LB
│       └── appointment/         # CloudFront edge (CloudWatch, not VictoriaMetrics)
```

## Running Locally

Requires Docker and the AWS profile `mzla-shared` (shared-services account `826971876779`). The
devcontainer in `.devcontainer/` has the pinned Terraform, tflint, checkov and AWS CLI, mounts your
`~/.aws` and sets `AWS_PROFILE=mzla-shared`. See [.devcontainer/README.md](.devcontainer/README.md).

Open it with the devcontainer CLI (`npm install -g @devcontainers/cli`), or in VS Code with the
[Dev Containers](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.remote-containers)
extension and **Dev Containers: Reopen in Container**. With the CLI, on the host:

```bash
devcontainer up --workspace-folder .
devcontainer exec --workspace-folder . bash
```

Inside the container:

```bash
aws sso login --use-device-code
cd terraform
terraform init -backend-config=backend-config.hcl
terraform plan -out=local.tfplan
terraform apply local.tfplan
```

`--use-device-code` prints a URL and code to open in a browser on the host, because the container
can't receive the browser callback. Logging in on the host also works, since the token cache is
shared.

A local apply goes around Atlantis, so:

- Apply only what an approved PR contains, from its branch rebased on `main`, and merge it right
  after. The plan then also includes anything merged but never applied, so read all of it.
- Any open PR whose branch lacks your change plans a revert of it until it is rebased, and your
  apply makes existing Atlantis plans stale. Re-run `atlantis plan` on those PRs.
- A local apply skips the Atlantis project lock but still takes the DynamoDB state lock, so it
  can't overlap an Atlantis plan or apply. If state changed after your plan, Terraform rejects
  `local.tfplan` as stale; plan again.
- `local.tfplan` holds secret values in plain text and sits in the mounted workspace, so it is on
  the host disk too. It is gitignored; delete it after applying.

## Dashboards

Dashboard JSON files live in `terraform/dashboards/`. Each file is loaded by a `grafana_dashboard` resource in `dashboards.tf`.

Datasource references in JSON use the VictoriaMetrics datasource UID (`P4169E866C3094E38`). If the datasource is ever recreated, update `terraform.tfvars` and the JSON files.

One dashboard queries CloudWatch instead, and is the one file loaded with `templatefile()` rather than `file()`: `dashboards/appointment/cloudfront-edge.json.tftpl`. It takes two variables, so nothing about it has to be hand-copied:

- `cloudwatch_tb_dev_uid` — `grafana_data_source.cloudwatch_tb_dev.uid`. That datasource is a managed resource with a server-assigned UID, so unlike the pre-existing, unmanaged VictoriaMetrics datasource it must never be written as a literal; a wrong literal applies cleanly and every panel renders "Datasource not found".
- `appointment_distribution_id` — seeds the Distribution picker's default value and its filter regex, keeping the dashboard on the same distribution the alert rules query.

A `.tftpl` file is still plain dashboard JSON: `${...}` is Terraform interpolation, while Grafana's own `$distribution_id` references are left alone by `templatefile()`.

If you add another templated dashboard, check `atlantis.yaml` first. Its `autoplan.when_modified` list **overrides** Atlantis's built-in `**/*.tf*` default, so a dashboard source is watched only if one of the listed globs matches its actual suffix — which is why both `dashboards/**/*.json` and `dashboards/**/*.tftpl` are listed. A dashboard file matched by neither produces no Atlantis project, so a PR touching only that file gets no plan, no `atlantis/plan` commit status and nothing to apply: it merges green, and the change then rides silently into whichever unrelated PR next triggers a plan, applied by a reviewer who never saw it.

### Modifying a Dashboard

The easiest workflow for complex changes:

1. Edit the dashboard in the Grafana UI
2. Go to dashboard settings > **JSON Model** > copy the full JSON
3. Paste it into the corresponding file in `terraform/dashboards/`, replacing the existing content
4. Run `terraform plan` to verify, then `terraform apply`

UI edits are **not persisted** — the next `terraform apply` will revert them. Always save changes back to this repo.

Exception: the `Developers` folder (`grafana_folder.developers`) is UI-only; Terraform leaves its contents alone. Don't export them into `terraform/dashboards/`.

### Adding a New Dashboard

1. Create or export the dashboard JSON from Grafana
2. Ensure all datasource references use `{"type": "prometheus", "uid": "P4169E866C3094E38"}`
3. Save to `terraform/dashboards/<folder>/<name>.json`
4. Add a folder in `folders.tf` if needed:
   ```hcl
   resource "grafana_folder" "my_folder" {
     title = "My Folder"
   }
   ```
5. Add a dashboard resource in `dashboards.tf`:
   ```hcl
   resource "grafana_dashboard" "my_dashboard" {
     folder      = grafana_folder.my_folder.id
     config_json = file("${path.module}/dashboards/my-folder/my-dashboard.json")
   }
   ```
6. Run `terraform plan` to verify, then `terraform apply`

### Adding a New Folder

Add a `grafana_folder` resource to `folders.tf`. The resource name is used as the reference in `dashboards.tf`.

## Infrastructure

| Component | Detail |
|-----------|--------|
| **Grafana** | [grafana.pi.thunderbird.net](https://grafana.pi.thunderbird.net) — deployed via ArgoCD on mzla-eks-shared01 |
| **Auth** | GitHub OAuth (thunderbird org), `platform-infrastructure` team = Admin |
| **Datasource** | VictoriaMetrics (Prometheus-compatible) at `vmselect-victoriametrics-victoria-metrics-k8s-stack.monitoring.svc:8481` |
| **Terraform state** | S3: `platform-grafana-terraform-state` / DynamoDB: `platform-grafana-terraform-lock` |
| **Grafana API token** | Secrets Manager: `mzla/shared-services/grafana-terraform` |
| **AWS account** | shared-services (`826971876779`), profile `mzla-shared` |

## Configuration

| Variable | Description |
|----------|-------------|
| `grafana_url` | Grafana instance URL |
| `prometheus_datasource_uid` | UID of the VictoriaMetrics datasource |

Values are set in `terraform/terraform.tfvars`. Look up the datasource UID from Grafana: **Connections > Data sources > VictoriaMetrics** > copy the UID from the URL.

## Bootstrap (one-time setup)

These steps were already completed during initial setup. Documented here for reference.

<details>
<summary>S3 state backend</summary>

```bash
aws s3api create-bucket --bucket platform-grafana-terraform-state \
  --region us-west-2 --create-bucket-configuration LocationConstraint=us-west-2
aws s3api put-bucket-versioning --bucket platform-grafana-terraform-state \
  --versioning-configuration Status=Enabled
aws s3api put-bucket-encryption --bucket platform-grafana-terraform-state \
  --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"aws:kms"}}]}'
aws s3api put-public-access-block --bucket platform-grafana-terraform-state \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

aws dynamodb create-table --table-name platform-grafana-terraform-lock \
  --attribute-definitions AttributeName=LockID,AttributeType=S \
  --key-schema AttributeName=LockID,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST --region us-west-2
```
</details>

<details>
<summary>Grafana service account token</summary>

1. Log into [grafana.pi.thunderbird.net](https://grafana.pi.thunderbird.net) as Admin
2. **Administration > Service accounts > Add service account**: name `terraform`, role `Admin`
3. **Add service account token** > generate and copy

```bash
aws secretsmanager create-secret \
  --name mzla/shared-services/grafana-terraform \
  --secret-string '{"grafana_service_account_token":"<TOKEN>"}' \
  --region us-west-2
```
</details>
