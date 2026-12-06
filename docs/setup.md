# Setting up a new machine

Everything needed to work on this repo from a fresh computer. Day-to-day commands (running checks, local dbt builds, previewing the dashboard) are in the README's [Development & deployment](../README.md#development--deployment) section. This page gets you to the point where they work.

## 1. Install the tools

| Tool | Version | Why |
|---|---|---|
| git | any | |
| Google Cloud CLI (`gcloud`, `bq`) | current | Auth, running jobs, querying BigQuery |
| Terraform | **1.14.3** exactly | Matches CI (`.github/workflows/ci.yml`) |
| Python | **3.13** | Matches every image ([0009](decisions/0009-runtime-versions.md)). macOS's built-in `python3` is 3.9 and too old: the tests fail on it |
| Docker Desktop | current | Previewing the dashboard in its production image; running Python 3.13 or dbt without installing them |
| GitHub CLI (`gh`) | optional | Watching CI runs from the terminal |

## 2. Get the code and a Python environment

```bash
git clone https://github.com/tylerjclifton/mbta-reliability-analytics.git
cd mbta-reliability-analytics
python3.13 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt        # every component plus ruff, sqlfluff, pytest
```

**On Windows?** Use PowerShell and the version launcher: a bare `python` is usually a Microsoft Store stub that prints an install prompt and exits, and the virtual environment activates from a different path.

```powershell
py -3.13 -m venv .venv; .\.venv\Scripts\Activate.ps1
pip install -r requirements.txt
```

**No Python 3.13 locally?** Run anything inside a container instead, for example:

```bash
docker run --rm -v "$PWD":/repo -w /repo python:3.13-slim sh -c \
  "pip install -q -r requirements.txt && pytest"
```

## 3. Sign in to Google Cloud

```bash
gcloud auth login                                  # the CLI itself
gcloud config set project mbta-reliability-analytics
gcloud auth application-default login              # credentials for dbt, Terraform, and Python clients
```

Containers that need Google access mount these credentials read-only: `-v ~/.config/gcloud:/root/.config/gcloud:ro -e GOOGLE_CLOUD_PROJECT=mbta-reliability-analytics`. On Windows they live in `%APPDATA%\gcloud` instead, so mount that path, and set `CLOUDSDK_PYTHON` to the CLI's bundled interpreter if `gcloud` is run from Git Bash.

**gcloud's default project.** This repo's project is `mbta-reliability-analytics`. Other projects get their own GCP project, so use a separate gcloud configuration per project (`gcloud config configurations create <name>`) rather than switching this one.

## 4. Terraform

```bash
cd infra && terraform init        # state lives in GCS (README, "Terraform state")
```

A local plan needs two things CI provides automatically:

```bash
USER_PROJECT_OVERRIDE=true GOOGLE_BILLING_PROJECT=mbta-reliability-analytics \
  terraform plan -var image_tag=$(git rev-parse --short=12 origin/main)
```

- `image_tag` has no default on purpose. Plan against the commit that's deployed ([0006](decisions/0006-deploy-only-through-ci.md)).
- The two environment variables give your local credentials a quota project. Without them, the Cloud Quotas API returns a 403 (`infra/quotas.tf`).
- Don't `apply` locally. Push to `main` and CI applies ([0005](decisions/0005-terraform-only-changes.md), [0006](decisions/0006-deploy-only-through-ci.md)).

## 5. Check that everything works

Run the checks CI runs, listed in the README's [Development & deployment](../README.md#development--deployment). If they pass, you're set up.

## Things that live outside the repo

Accounts and settings the project depends on but Terraform doesn't manage, plus one setting that's easy to forget. Some lapsing would take the site down with no alert:

| What | Where | Notes |
|---|---|---|
| **tylerclifton.com** | Squarespace Domains | Expires **2027-08-03**. Keep auto-renew on |
| **GCP billing account** | Cloud Console → Billing | The payment card must stay valid, or the whole project stops |
| **$5/month budget** | Billing → Budgets | Created with `gcloud billing budgets`; alerts only, never stops anything. Emails the billing admin, the same account as `alert_email` (thresholds: README, [Cost](../README.md#cost)) |
| **MBTA API key value** | Secret Manager, `mbta-api-key` | Terraform owns the secret; the value is added by hand ([runbook](runbook.md#rotate-the-mbta-api-key)) |
| **GitHub `production` environment** | Repo settings → Environments | The deploy job runs in it |
| **Failure-alert email** | `alert_email` in `infra/variables.tf` | The one item here that is in code; listed so the inbox it names stays checked |
