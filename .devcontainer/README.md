# Devcontainer — Platform Grafana

Development environment for running Terraform plan and apply locally, plus the checks CI runs.
Tools are pinned in `devcontainer.json`; feature digests are pinned in `devcontainer-lock.json`.

## Tools included

| Tool | Version | Pinned to |
|------|---------|-----------|
| Terraform | 1.15.8 | `terraform_version` in `atlantis.yaml` |
| tflint | 0.66.0 | latest release, which CI's `setup-tflint@v4` installs |
| checkov | 3.2.506 | the image in CI's pinned `checkov-action` |
| AWS CLI | 2.34.54 | |
| Python | 3.13.13 | |
| GitHub CLI (`gh`) | unpinned | pulled in by the Terraform feature |

CI's `setup-terraform@v3` installs the latest Terraform for `fmt` and `validate`. The container
uses the Atlantis version because that is the one that plans and applies.

---

## Opening the container

VS Code: install the [Dev Containers](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.remote-containers)
extension, open the repo, then **Dev Containers: Reopen in Container**.

devcontainer CLI (`npm install -g @devcontainers/cli`):

```bash
devcontainer up --workspace-folder .
devcontainer exec --workspace-folder . bash
```

---

## AWS credentials

`devcontainer.json` bind-mounts the host's `~/.aws` to `/home/vscode/.aws` and sets
`AWS_PROFILE=mzla-shared`. Nothing is copied into the image.

The mount is read-write because `aws sso login` writes its token to `~/.aws/sso/cache` and the
CLI caches role credentials in `~/.aws/cli/cache`. A read-only mount would make login fail inside
the container. A token from logging in on either side works on the other straight away.

`~/.aws` must exist on the host before the container starts, or the mount fails.

```bash
aws sso login
```

On a headless machine where the callback port isn't forwarded, use the device code flow:

```bash
aws sso login --no-browser --use-device-code
```

---

## Running Terraform

See [Running Locally](../README.md#running-locally) in the top-level README for plan, apply and
how a local apply interacts with Atlantis.

---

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

`terraform init` on Linux adds `linux_amd64` hashes to `terraform/.terraform.lock.hcl`. Leave them
out of unrelated PRs.

---

## Troubleshooting

**`Token does not exist` or `Error loading SSO Token`**: the SSO session expired. Run
`aws sso login` again.

**`terraform init` fails with backend errors**: check `terraform/backend-config.hcl` still sets
`profile = "mzla-shared"` and that `aws sts get-caller-identity` returns account `826971876779`.
