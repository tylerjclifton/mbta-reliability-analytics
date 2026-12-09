# Runbook

How to do the occasional operational tasks. Every command assumes `gcloud` is signed in to `mbta-reliability-analytics` ([setup](setup.md)), and jobs run in `us-east1`.

## Jobs

### Run a job now

```bash
gcloud run jobs execute <job> --region us-east1 --wait   # ingest-mbta-alerts, ingest-mbta-stops, transform, …
```

A transform run started this way builds everything, including the slow-changing models the hourly runs skip ([0017](decisions/0017-slow-changing-models-build-daily.md)). Run one after a weather, ridership, stops, or shapes backfill to show it on the dashboard before the next daily run.

An ingest job run this way appends to production bronze, which is permanent ([0001](decisions/0001-append-only-bronze.md)). To try out an ingest change, run the script locally instead: it writes to `dev_bronze` ([0012](decisions/0012-local-ingest-writes-dev-bronze.md)).

```bash
PYTHONPATH=ingest python ingest/<job>/main.py   # → dev_bronze.<table>; rows expire after 7 days
```

### Backfill weather

NOAA revises recent days, so the job re-pulls a window. Widen it for a one-off backfill (800 days is about 2 years). The override applies to that execution only. Weather should reach back as far as ridership (2014-01-01 since 2026-11-03), or the transform warns about ridership days without weather.

```bash
gcloud run jobs execute ingest-noaa-weather --region us-east1 --update-env-vars LOOKBACK_DAYS=800
```

### Backfill ridership

The ridership layer holds only its last two years. Days before 2024-10-01 come from the MBTA's yearly archive, loaded by the same job in archive mode ([0015](decisions/0015-ridership-history-from-archive.md)). It was loaded once, on 2026-11-03; re-run it only if the MBTA revises past years.

```bash
gcloud run jobs execute ingest-mbta-gated-entries --region us-east1 --update-env-vars FROM_ARCHIVE=true --wait
```

### Backfill ferry trips, subway trip times, or commuter rail reliability

Three jobs keep only a recent window of service each week (`LOOKBACK_DAYS`), since each source is long and the MBTA publishes it weeks or months late:

| Job | Window | Loaded whole once |
|---|---|---|
| `ingest-mbta-ferry-trips` | Last year | 2018-11 on, ~400,000 trip legs ([0018](decisions/0018-ridership-for-every-mode.md)) |
| `ingest-mbta-excess-trip-time` | Last 120 days | 2022 on, ~390,000 rows ([0019](decisions/0019-reliability-riders-feel.md)) |
| `ingest-mbta-commuter-rail-reliability` | Last 120 days | 2016 on, ~110,000 rows ([0019](decisions/0019-reliability-riders-feel.md)) |

Each was loaded whole when it was added. Re-run one whole only if the MBTA revises older years:

```bash
gcloud run jobs execute <job> --region us-east1 --wait --update-env-vars LOOKBACK_DAYS=4000
```

### Load the LAMP alerts archive

`ingest-lamp-alerts` runs weekly and loads only the rows LAMP modified in the last two weeks: the alerts the 15-minute snapshots missed, and the MBTA's close times ([0016](decisions/0016-alerts-before-capture-from-lamp.md)). Run it by hand after a missed week, or with a longer window to pick up a correction LAMP makes to older alerts; silver drops the rows a load repeats.

Keep whole-file loads rare. One adds the whole archive to bronze (~3.4 GB uncompressed, several minutes in ~50 batches), and `silver.lamp_alerts__base` rereads every load after a new one, so a dozen would push that rebuild past the 50 GiB per-query limit.

```bash
gcloud run jobs execute ingest-lamp-alerts --region us-east1 --wait                                       # the usual two weeks
gcloud run jobs execute ingest-lamp-alerts --region us-east1 --wait --update-env-vars LOOKBACK_DAYS=4000  # the whole file
```

### Rebuild an incremental silver table

The three incremental silver tables skip what they've already processed: `silver.mbta_alerts__base` reads only new snapshots, `silver.lamp_alerts__base` reads bronze only when there's a new LAMP load, and `silver.mbta_ferry_trips__base` reads only new ferry loads. If their logic changes in a way that needs history reprocessed, rebuild them from bronze. A rebuild costs cents, but rebuilding the snapshot table reads every alert snapshot, so it outgrows the 50 GiB per-query limit around mid-2030 ([roadmap](roadmap.md#dated-upkeep)).

```bash
cd transform
dbt build --no-partial-parse --profiles-dir . --target local --full-refresh --select <model>   # in dev_silver first
dbt build --no-partial-parse --profiles-dir . --target gcp   --full-refresh --select <model>   # then production silver
```

The second command runs with your own credentials against production silver. It rebuilds only that table from bronze, and bronze is never touched. The next hourly transform carries on incrementally from there.

**Adding a column to one of these tables needs this rebuild right after the deploy.** Each incremental run reads the table's existing rows back to merge them, so a new column fails the run until the table has it (2026-11-05: the deploy's transform failed on `alert_closed_at`, and every hourly run would have too). Push, then rebuild production straight away and rerun the transform: `gcloud run jobs execute transform --region us-east1 --wait`. Gold keeps the last good build meanwhile.

`--no-partial-parse` makes dbt re-read every model's settings instead of trusting its cache in `target/`. On 2026-11-03 a stale cache had lost the folders' `+schema`, and a local build wrote to production silver. The local profile now falls back to `dev_silver` (`transform/profiles.yml`), but production commands have no such net. Before a production rebuild, check where the model will land: `dbt ls --no-partial-parse --profiles-dir . --target gcp --select <model> --output json --output-keys "name schema"`.

### When an ingest job says a source changed shape

Some jobs refuse a value they can't read rather than loading it as NULL, so an upstream retyping stops the run instead of quietly landing wrong instants in a TIMESTAMP column. `ingest-mbta-ferry-trips` does this for the scheduled times: `mbta_sched_arrival: 15 of 76116 values are neither a time nor "NA" — the ArcGIS layer changed shape`.

Read the layer's own field types before changing any code — the message says the shape moved, not which way:

```bash
curl -s 'https://services1.arcgis.com/ceiitspzDAHrdGO1/arcgis/rest/services/MBTA_Ferry_Daily_Ridership_by_Trip_Route_and_Stop/FeatureServer/0?f=json' \
  | python -c 'import json,sys; [print(f["name"], f["type"]) for f in json.load(sys.stdin)["fields"]]'
```

`esriFieldTypeDate` is epoch milliseconds; `esriFieldTypeString` is Eastern local text. On 2026-12-07 both scheduled times went from the first to the second ([0018](decisions/0018-ridership-for-every-mode.md)), and reading that text as epoch milliseconds would have passed silently: `pd.to_datetime(unit='ms')` falls back to parsing a string and labels Eastern as UTC, four hours off, with every value still a valid timestamp. Check the upstream types; don't just make the parse stop raising.

Bronze is append-only ([0001](decisions/0001-append-only-bronze.md)) and its column types belong to Terraform ([0013](decisions/0013-bronze-tables-in-terraform.md)), so a retyped source is read into the type bronze already declares, at ingest, rather than by changing the column. Earlier runs' instants stay comparable with the new ones.

Two tests catch this class of change if a guard ever doesn't: `ferry_times_agree_with_schedule` fails when a load's scheduled and actual departures stop agreeing, and `alert_times_carry_an_offset` fails if the alerts feed drops the UTC offsets that make `TIMESTAMP()` correct.

## Deploys

### Check what's deployed

Each deploy tags every image with its commit (the first 12 characters of the SHA), so the dashboard's image says which commit is live:

```bash
gcloud run services describe serve --region us-east1 --format="value(spec.template.spec.containers[0].image)"
# …/frontend/serve:42e675d0ce5c   → compare with: git log --oneline -3
```

To follow a CI run itself, use the Actions tab on GitHub or `gh run watch`. GitHub's API also answers without `gh`, but unauthenticated requests are limited to 60 an hour, so don't poll it in a loop:

```bash
curl -s "https://api.github.com/repos/tylerjclifton/mbta-reliability-analytics/actions/runs?per_page=1" \
  | python3 -c "import json,sys; r=json.load(sys.stdin)['workflow_runs'][0]; print(r['head_sha'][:7], r['status'], r['conclusion'])"
```

### Roll back a deploy

Re-run the GitHub Actions deploy for an earlier commit, or revert the commit and push. Artifact Registry keeps the 5 most recent images ([0006](decisions/0006-deploy-only-through-ci.md)).

### Add a new source

Every deploy ends with a transform run, whose freshness check fails on an empty bronze table. So a new source ships in two pushes ([0006](decisions/0006-deploy-only-through-ci.md)):

1. Push the ingest job, its bronze table (`local.bronze_tables` in `infra/bigquery.tf`), and its schedule, with no models that read it. Declare the table in `transform/models/bronze/_bronze__sources.yml` with no freshness check yet, so prose may name it (the conventions check) and the deploy's freshness check skips it.
2. Once that deploy passes, seed the table: `gcloud run jobs execute ingest-<source>-<entity> --region us-east1 --wait`. Check the rows landed in `bronze.<source>_<entity>`.
3. Push the table's freshness check, tagged `daily` unless its ingest runs more than once a day ([0017](decisions/0017-slow-changing-models-build-daily.md)), and the models that read it.

### Clean up after renaming a dbt model

dbt doesn't drop a renamed model's old view or table, so it stays in `silver` or `gold` until removed ([0010](decisions/0010-silver-naming-and-materialization.md)). After the deploy that renames it passes, confirm the new object exists, then drop the old one:

```bash
bq ls mbta-reliability-analytics:silver                        # the new name is there
bq rm -f -t mbta-reliability-analytics:silver.<old_model_name>
```

These are dbt's objects, not Terraform's, so this isn't drift. Never run `bq rm` on anything in `bronze`.

## Maintenance

### Check that alert emails work

Safe, and touches no data. It fails the yearly routes job on purpose: attempt 1 only warns, attempt 2 alerts, so it also exercises the retry logic. Last verified end to end on 2026-10-31 (email from `alerting-noreply@google.com`).

```bash
gcloud run jobs execute ingest-mbta-routes --region us-east1 --wait \
  --args=-c,"import sys; sys.argv = ['mbta-routes/main.py']; from common import run; raise RuntimeError('TEST ALERT - deliberate failure; no data was touched')"
```

Don't put commas in the Python code, since `--args` splits on them. The email arrives within about a minute. The test leaves a failed execution in the job's history, which is expected.

### Investigate a budget alert

The budget email names a threshold or a forecast, never a cause, and Artifact Registry's share of a month is settled only at its close, so an email in the first days of a month is usually about the month before ([0004](decisions/0004-per-query-cost-limits.md)). Both overruns so far were the image registry.

**Which month, and whether it already happened.** The email's "Budget period" line says which month it covers, and whether spend crossed a threshold or is only forecast to.

**The registry, the usual cause.** More than a couple of GB in total means the cleanup policy has stopped holding (`infra/artifact-registry.tf`). It is billed on the month's average, so a spike that is already over still lands on that month's bill.

```bash
gcloud artifacts repositories list --format="table(name,sizeBytes)"
```

**Query volume so far this month,** against the free 1 TiB:

```bash
bq query --use_legacy_sql=false 'SELECT ROUND(SUM(total_bytes_billed)/POW(1024,4),3) AS tib_mtd, COUNT(*) AS jobs FROM `region-us-east1`.INFORMATION_SCHEMA.JOBS_BY_PROJECT WHERE creation_time >= TIMESTAMP_TRUNC(CURRENT_TIMESTAMP(), MONTH) AND job_type = "QUERY"'
```

**What it actually cost.** No API reports spend: open Billing → Reports, set the month, and group by SKU. That is the only place the billed numbers are, so any figure in this repo not taken from there is an estimate.

**Storage is a false lead.** `bronze` is billed on physical bytes ([0014](decisions/0014-bronze-physical-storage-billing.md)), so its logical size — and Cloud Monitoring's `stored_bytes`, which reports logical — run about 44× higher than what is billed. Logical passing 10 GiB costs nothing.

### Rotate the MBTA API key

```bash
printf '%s' "<new key>" | gcloud secrets versions add mbta-api-key --data-file=-
```

Jobs read the `latest` version at their next run.

### Rename a bronze table

Terraform can rename a table only by replacing it, which would lose its history, so a rename is done in BigQuery and then adopted ([0013](decisions/0013-bronze-tables-in-terraform.md)). For a live table, start right after an ingest run so the next one is about 15 minutes off.

1. Rename it, and for a live table point its job at the new name straight away:

   ```bash
   bq query --use_legacy_sql=false \
     'ALTER TABLE `mbta-reliability-analytics.bronze.<old_name>` RENAME TO <new_name>'
   gcloud run jobs update ingest-<job> --region us-east1 --update-env-vars BQ_TABLE_ID=<new_name>
   ```

   To check the SQL first without renaming anything, run the same `bq query` with `--dry_run`.

2. For a live table, run the job (`gcloud run jobs execute ingest-<job> --region us-east1 --wait`) and confirm rows landed in `bronze.<new_name>`.
3. In `infra/bigquery.tf`, change the key in `local.bronze_tables` and add a block that adopts the renamed table:

   ```hcl
   import {
     to = google_bigquery_table.bronze["<new_name>"]
     id = "projects/${var.project_id}/datasets/bronze/tables/<new_name>"
   }
   ```

   Each job's `BQ_TABLE_ID` is looked up from its name (`ingest-<source>-<entity>` writes `<source>_<entity>`, in `infra/cloud-run-jobs.tf`). If a live table's new name doesn't match its job, the plan fails to find the table. Either set the job's `table` to the new name, or rename the job too.

   **Renaming a job takes two pushes.** Every Cloud Run job has deletion protection on, and Terraform can't destroy a job whose state still says so (2026-11-14: the ridership rename's first apply stopped there). So the first push adds the new job and keeps the old one, unscheduled, with `deletion_protection = false` and `table` set to the renamed table. Once it's applied, the second push removes the old job, along with the `import` blocks.
4. Plan locally: it must show 1 import and 0 to destroy. Push, and remove the `import` block in a follow-up commit once it's applied.

### Retire a bronze table

Bronze is never trimmed, with one exception: a table whose contents bronze already holds elsewhere ([0020](decisions/0020-collect-broadly-show-what-is-used.md)). Bronze tables are protected twice, by `prevent_destroy` and by deletion protection, so retiring one takes two pushes.

1. In `infra/bigquery.tf`, move the table's entry from `local.bronze_tables` to `local.retiring_bronze_tables`, and add a block so Terraform keeps the same table:

   ```hcl
   moved {
     from = google_bigquery_table.bronze["<name>"]
     to   = google_bigquery_table.retiring_bronze["<name>"]
   }
   ```

   Plan locally: it must show the move and deletion protection turning off (1 to change), and 0 to destroy. Push.
2. Once that's applied, remove the entry and the `moved` block, and the table's declaration in `transform/models/bronze/_bronze__sources.yml`. Plan: 1 to destroy, the retiring table and nothing else. Push.
