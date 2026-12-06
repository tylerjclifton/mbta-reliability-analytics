# ══════════════════════════════════════════════════════════════════════════════
# Monitoring — email alerts for failures, data warnings, and cost
#
#   <job> failed            one policy per Cloud Run job; emails the job's
#                           own failure report (error + traceback or dbt
#                           summary).
#   transform hasn't        backstop for failures a job can't report itself:
#   succeeded in 3 hours    timeouts, out-of-memory kills, the scheduler not
#                           starting it. An ingest job failing that way is
#                           caught by the transform's freshness check instead.
#   transform warned        a test or freshness check at warn severity fired;
#                           the run still succeeded. At most one email a day.
#   image registry is       a repository passed 10 GiB,
#   larger than expected    so the cleanup policy isn't holding. Registry
#                           storage is billed on the month's average, so this
#                           catches growth in hours, not at month close
#                           (decision 0004).
#   BigQuery billed more    a day's billed bytes passed 26 GiB,
#   than expected           about 0.8 TiB a month against the free 1 TiB.
#                           Query cost follows how many queries run, not
#                           their size.
#
# Report contract (ingest/common/run.py, transform/run.py): a failed run prints
# one JSON line to stdout, which Cloud Run logs as structured data:
#   {"severity": "ERROR", "event": "job_failed", "job": "<job>", "message": "<summary>\n\n<details>"}
# Only a task's final attempt reports job_failed; an attempt Cloud Run will
# retry reports attempt_failed (WARNING), so retried blips send no email. A
# transform run whose checks warned prints the same shape with "severity":
# "WARNING" and "event": "job_warned".
# ══════════════════════════════════════════════════════════════════════════════

locals {
  # Every Cloud Run job, by name (ingest-mbta-alerts, …, transform).
  pipeline_jobs = toset(concat(
    [for job in google_cloud_run_v2_job.ingest : job.name],
    [google_cloud_run_v2_job.transform.name],
  ))
}

resource "google_monitoring_notification_channel" "email" {
  display_name = "Pipeline alerts"
  type         = "email"
  labels = {
    email_address = var.alert_email
  }
}

# ── Job failure reports ───────────────────────────────────────────────────────

resource "google_monitoring_alert_policy" "job_failed" {
  for_each = local.pipeline_jobs

  display_name = "${each.key} failed"
  combiner     = "OR"

  conditions {
    display_name = "${each.key} logged a failure report"
    condition_matched_log {
      filter = <<-EOT
        resource.type="cloud_run_job"
        resource.labels.job_name="${each.key}"
        jsonPayload.event="job_failed"
      EOT
      # Copied from the log entry into the email (documentation below).
      label_extractors = {
        error     = "EXTRACT(jsonPayload.message)"
        execution = "EXTRACT(labels.\"run.googleapis.com/execution_name\")"
      }
    }
  }

  alert_strategy {
    # At most one email per job every 6 hours while it keeps failing (the
    # alerts job runs every 15 minutes, so a lasting outage would otherwise
    # send dozens).
    notification_rate_limit {
      period = "21600s"
    }
    # Close the alert 30 minutes (the minimum) after the last failure.
    auto_close = "1800s"
  }

  notification_channels = [google_monitoring_notification_channel.email.id]

  documentation {
    subject   = "${each.key} failed"
    mime_type = "text/markdown"
    content   = <<-EOT
      **${each.key}** failed (execution $${log.extracted_label.execution}). Its error report:

      ```
      $${log.extracted_label.error}
      ```

      Executions and full logs: https://console.cloud.google.com/run/jobs/details/${var.location}/${each.key}/executions?project=${var.project_id}

      While it keeps failing you'll get at most one email every 6 hours.
    EOT
  }
}

# ── Transform warnings ────────────────────────────────────────────────────────

resource "google_monitoring_alert_policy" "transform_warned" {
  display_name = "transform warned"
  combiner     = "OR"

  conditions {
    display_name = "transform logged a warning report"
    condition_matched_log {
      filter = <<-EOT
        resource.type="cloud_run_job"
        resource.labels.job_name="${google_cloud_run_v2_job.transform.name}"
        jsonPayload.event="job_warned"
      EOT
      # Copied from the log entry into the email (documentation below).
      label_extractors = {
        warnings  = "EXTRACT(jsonPayload.message)"
        execution = "EXTRACT(labels.\"run.googleapis.com/execution_name\")"
      }
    }
  }

  alert_strategy {
    # A warning repeats every run until its cause is fixed, and it holds
    # nothing back, so a daily digest is enough.
    notification_rate_limit {
      period = "86400s"
    }
    # Close the alert 30 minutes (the minimum) after the last warning.
    auto_close = "1800s"
  }

  notification_channels = [google_monitoring_notification_channel.email.id]

  documentation {
    subject   = "transform warned"
    mime_type = "text/markdown"
    content   = <<-EOT
      The **transform** succeeded, but some of its checks warned (execution $${log.extracted_label.execution}):

      ```
      $${log.extracted_label.warnings}
      ```

      A warning doesn't stop the run or hold data back from gold: it flags data worth a look, such as a value out of its expected range or an ingest running late. Each check's thresholds and the reason it warns rather than fails are in its yml (transform/models/).

      Executions and full logs: https://console.cloud.google.com/run/jobs/details/${var.location}/${google_cloud_run_v2_job.transform.name}/executions?project=${var.project_id}

      While warnings continue you'll get at most one email a day.
    EOT
  }
}

# ── Backstop: transform not succeeding ────────────────────────────────────────

resource "google_monitoring_alert_policy" "transform_not_succeeding" {
  display_name = "transform hasn't succeeded in 3 hours"
  combiner     = "OR"

  conditions {
    display_name = "No successful transform execution for 3 hours"
    condition_absent {
      filter   = <<-EOT
        resource.type = "cloud_run_job"
        AND resource.labels.job_name = "${google_cloud_run_v2_job.transform.name}"
        AND metric.type = "run.googleapis.com/job/completed_execution_count"
        AND metric.labels.result = "succeeded"
      EOT
      duration = "10800s" # three missed hourly runs
      aggregations {
        alignment_period   = "3600s"
        per_series_aligner = "ALIGN_SUM"
      }
    }
  }

  notification_channels = [google_monitoring_notification_channel.email.id]

  documentation {
    subject   = "transform hasn't succeeded in 3 hours"
    mime_type = "text/markdown"
    content   = <<-EOT
      The hourly transform hasn't completed successfully in 3 hours, so the dashboard's data is going stale.

      If you also got a **transform failed** email, it has the cause. If not, the job never got to report one: it timed out, ran out of memory, or wasn't started by Cloud Scheduler.

      Executions and full logs: https://console.cloud.google.com/run/jobs/details/${var.location}/${google_cloud_run_v2_job.transform.name}/executions?project=${var.project_id}
    EOT
  }
}

# ── Cost guardrails ───────────────────────────────────────────────────────────
# These watch a rate, not a bill. The budget's own emails are the only signal
# tied to money, and Artifact Registry's share of a month is settled only at
# its close, so a registry that grew through October and November was first
# reported in December, long after the spend (README, Cost). Both thresholds
# sit well above normal use and far below a runaway, so either one firing
# means something changed, not that a limit was reached.

resource "google_monitoring_alert_policy" "registry_grew" {
  display_name = "image registry is larger than expected"
  combiner     = "OR"

  conditions {
    display_name = "a repository holds more than 10 GiB"
    condition_threshold {
      filter = <<-EOT
        metric.type = "artifactregistry.googleapis.com/repository/size"
        AND resource.type = "artifactregistry.googleapis.com/Repository"
      EOT
      # Steady state is about 1.2 GB across both repositories, and the extra
      # version a deploy leaves has peaked at 5 GB; the growth this is meant
      # to catch reached 543 GB. The metric is written only while a build or
      # a cleanup runs, so the check sees whatever the last one left.
      comparison      = "COMPARISON_GT"
      threshold_value = 10 * 1024 * 1024 * 1024 # 10 GiB, per repository
      duration        = "0s"
      aggregations {
        alignment_period   = "600s"
        per_series_aligner = "ALIGN_MAX"
      }
    }
  }

  alert_strategy {
    # Only log-based policies may set a notification rate limit, so auto_close
    # paces these instead: the incident closes after a day and reopens on the
    # next sample still over, which is about one email a day while it lasts.
    auto_close = "86400s"
  }

  notification_channels = [google_monitoring_notification_channel.email.id]

  documentation {
    subject   = "image registry is larger than expected"
    mime_type = "text/markdown"
    content   = <<-EOT
      A repository in Artifact Registry holds more than 10 GiB. Steady state is about 1.2 GB across both, so the cleanup policy in `infra/artifact-registry.tf` has stopped holding.

      Registry storage is billed on the month's average size, so every day this stays high is spend a later fix can't recover. Which repository, and what it keeps:

      ```
      gcloud artifacts repositories list --format="table(name,sizeBytes)"
      gcloud artifacts docker images list ${var.location}-docker.pkg.dev/${var.project_id}/backend --include-tags
      ```

      The runbook's "Investigate a budget alert" has the rest of the checks.
    EOT
  }
}

resource "google_monitoring_alert_policy" "query_volume_grew" {
  display_name = "BigQuery billed more than expected"
  combiner     = "OR"

  conditions {
    display_name = "a day billed more than 26 GiB"
    condition_threshold {
      filter = <<-EOT
        metric.type = "bigquery.googleapis.com/query/scanned_bytes_billed"
        AND resource.type = "global"
      EOT
      # About 19.7 GiB a day is normal (README, Cost). 26 GiB sustained is
      # roughly 0.8 TiB a month against the free 1 TiB, so this fires with a
      # fifth of the allowance still left. Summed across query priorities.
      comparison      = "COMPARISON_GT"
      threshold_value = 26 * 1024 * 1024 * 1024 # 26 GiB in a day
      duration        = "0s"
      aggregations {
        alignment_period     = "86400s"
        per_series_aligner   = "ALIGN_SUM"
        cross_series_reducer = "REDUCE_SUM"
      }
    }
  }

  alert_strategy {
    # As above, auto_close rather than a rate limit. The cause is usually a
    # change that landed rather than something that passes on its own, so a
    # daily reminder is the right cadence.
    auto_close = "86400s"
  }

  notification_channels = [google_monitoring_notification_channel.email.id]

  documentation {
    subject   = "BigQuery billed more than expected"
    mime_type = "text/markdown"
    content   = <<-EOT
      BigQuery billed more than 26 GiB of query in a day, against about 19.7 GiB on a normal one. Sustained, that is roughly 0.8 TiB a month of the free 1 TiB.

      Cost follows how many queries run, not how much data they read, since every query bills at least 10 MB (decision 0004). A new model or test, a loop in the dashboard, or a backfill can each do it. What ran, by the account that ran it:

      ```
      bq query --use_legacy_sql=false 'SELECT user_email, COUNT(*) AS jobs, ROUND(SUM(total_bytes_billed)/POW(1024,3),1) AS gib FROM `region-${var.location}`.INFORMATION_SCHEMA.JOBS_BY_PROJECT WHERE creation_time >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 DAY) AND job_type = "QUERY" GROUP BY user_email ORDER BY gib DESC'
      ```

      Each deploy runs one extra full transform, about 2 GiB, so a day with several deploys can cross this with nothing wrong.
    EOT
  }
}
