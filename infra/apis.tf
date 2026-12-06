# ══════════════════════════════════════════════════════════════════════════════
# APIs — every Google API enabled on the project
#
# All of them, so a plan is empty when code and project agree and nothing is
# enabled that no one chose. Unused APIs from the default "Google Cloud APIs"
# bundle (Dataplex, Datastore, Analytics Hub, BigQuery Data Transfer, …) were
# disabled in 2026-10. disable_on_destroy = false everywhere: removing an entry
# here stops Terraform managing it but never switches the API off underneath a
# running service.
#
# Checked 2026-12-06: these 26 are exactly what the project has enabled.
# ══════════════════════════════════════════════════════════════════════════════

locals {
  project_apis = {
    # Data.
    bigquery         = "bigquery.googleapis.com"        # warehouse (bronze/silver/gold)
    bigquery_storage = "bigquerystorage.googleapis.com" # fast table reads; required by BigQuery

    # Compute + scheduling.
    run             = "run.googleapis.com"            # ingest/transform jobs, dashboard service
    cloud_scheduler = "cloudscheduler.googleapis.com" # cron triggers
    cloud_trace     = "cloudtrace.googleapis.com"     # required by Cloud Scheduler

    # Cost guardrails (the budget itself lives on the
    # billing account, outside Terraform).
    billing_budgets = "billingbudgets.googleapis.com"
    cloud_quotas    = "cloudquotas.googleapis.com" # BigQuery daily query quota (quotas.tf)

    # Images + secrets.
    artifact_registry = "artifactregistry.googleapis.com" # Docker images
    secret_manager    = "secretmanager.googleapis.com"    # MBTA API key

    # Storage (Terraform state bucket).
    storage           = "storage.googleapis.com"
    storage_api       = "storage-api.googleapis.com"
    storage_component = "storage-component.googleapis.com"

    # Identity, logging, and platform plumbing.
    iam                    = "iam.googleapis.com"
    iam_credentials        = "iamcredentials.googleapis.com" # short-lived tokens (Scheduler → Run, GitHub → deployer)
    sts                    = "sts.googleapis.com"            # exchanges GitHub OIDC tokens (deploy.tf)
    logging                = "logging.googleapis.com"
    monitoring             = "monitoring.googleapis.com"
    cloud_resource_manager = "cloudresourcemanager.googleapis.com"
    service_management     = "servicemanagement.googleapis.com"
    service_usage          = "serviceusage.googleapis.com"

    # Enabled but not used by the pipeline, and listed so a plan stays empty
    # (decision 0005). Cloud Build, with the Pub/Sub it requires, is left from
    # a 2026-07 experiment and unused since 2026-07-21; Google turns the rest
    # on by itself alongside the console's AI features. Nothing here needs to
    # stay: each can be dropped from this map and disabled by hand.
    cloud_build           = "cloudbuild.googleapis.com"
    pubsub                = "pubsub.googleapis.com"
    cloud_ai_companion    = "cloudaicompanion.googleapis.com"
    gemini_data_analytics = "geminidataanalytics.googleapis.com"
    app_optimize          = "appoptimize.googleapis.com"
    telemetry             = "telemetry.googleapis.com"
  }
}

resource "google_project_service" "api" {
  for_each = local.project_apis

  service            = each.value
  disable_on_destroy = false
}
