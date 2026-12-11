# Devcontainer — Platform Grafana

Development environment for running Terraform plan and apply locally, plus the checks CI runs.
Tools are pinned in `devcontainer.json`; feature digests are pinned in `devcontainer-lock.json`.
For opening the container, logging in, and plan and apply, see
[Running Locally](../README.md#running-locally).

Tested with Docker on Linux. Other hosts, including native Windows (no `HOME`) and rootless
Podman, are untested.

## Tools included

| Tool | Version | Pinned to |
|------|---------|-----------|
| Terraform | 1.15.8 | `terraform_version` in `atlantis.yaml` |
| tflint | 0.66.0 | latest release as of 2026-12; CI's `setup-tflint@v4` installs latest, unpinned |
| checkov | 3.2.506 | the image in CI's SHA-pinned `checkov-action`; installed with pipx via the Python feature |
| AWS CLI | 2.34.54 | |
| Python | 3.13.13 | |
| GitHub CLI (`gh`) | unpinned | pulled in by the Terraform feature |

CI's `setup-terraform@v3` installs the latest Terraform for `fmt` and `validate`. The container
uses the Atlantis version because that is the one that plans and applies.

## AWS credentials

`devcontainer.json` mounts the host's `~/.aws` read-only at `/home/vscode/.aws`, with two
read-write mounts on top:

- `~/.aws/sso/cache`, where `aws sso login` writes its token;
- `~/.aws/cli/cache`, where the CLI caches role credentials.

`initializeCommand` creates both directories on the host before the container starts. A login on
either side is picked up by the other straight away. The read-only base means nothing in the
container can change the host's `config` or `credentials`, but every profile in them, not only
`mzla-shared`, is readable inside the container. Nothing is copied into the image.

## Checks CI runs

```bash
terraform fmt -check -recursive

cd terraform
terraform init -backend=false
terraform validate
cd ..

tflint --recursive --config "$PWD/.tflint.hcl" --chdir terraform

checkov --config-file .checkov.yml
```

`terraform init` adds an `h1:` hash for the container's platform to each provider in
`terraform/.terraform.lock.hcl`. Leave that change out of unrelated PRs.

## Troubleshooting

**`Token does not exist` or `Error loading SSO Token`**: the SSO session expired. Run
`aws sso login --use-device-code` again.

**`terraform init` fails with backend errors**: check `terraform/backend-config.hcl` still sets
`profile = "mzla-shared"` and that `aws sts get-caller-identity` returns account `826971876779`.
