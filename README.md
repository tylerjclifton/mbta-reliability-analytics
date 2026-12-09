# MBTA Reliability Analytics

[![CI](https://github.com/tylerjclifton/mbta-reliability-analytics/actions/workflows/ci.yml/badge.svg)](https://github.com/tylerjclifton/mbta-reliability-analytics/actions/workflows/ci.yml)

A full-stack data engineering project tracking MBTA rail reliability, ridership, and weather across the Red, Orange, Blue, and Green Lines, and riders on every MBTA mode.

**Live dashboard:** [tylerclifton.com](https://tylerclifton.com)

**Docs:** [setup on a new machine](docs/setup.md) · [runbook](docs/runbook.md) · [decision records](docs/decisions/README.md) · [roadmap](docs/roadmap.md) · [conventions](conventions/README.md)

---

## What it does

Ingests data from thirteen sources on an automated schedule, transforms it through a medallion architecture, and serves a live analytics dashboard.

| Source | Data | Schedule | Each run pulls |
|---|---|---|---|
| MBTA Alerts API | Service alerts (delays, suspensions, closures) | Every 15 minutes | Whole live feed, every mode (snapshot); the dashboard uses rail |
| MBTA Routes API | Route metadata (names, types, colors) | Yearly — Jan 1 | The rail routes (snapshot) |
| MBTA Stops API | Stations and their platforms, with coordinates | Weekly — Mondays 6:30AM ET | Every rail station and the stops inside it (snapshot) |
| MBTA Shapes API | The path each rail line follows, for the map | Weekly — Mondays 6:45AM ET | Every shape of each rail route (snapshot) |
| NOAA GHCN-Daily | Daily temperature, precipitation, snowfall at Boston Logan | Daily — 6AM ET | Last 10 days (NOAA revises recent days) |
| MBTA LAMP archive | Every alert since 2018 (the MBTA's own archive of the alerts feed) | Weekly — Mondays 7AM ET | The rows LAMP modified in the last two weeks (the whole archive was loaded once); supplies alerts the snapshots never saw ([0016](docs/decisions/0016-alerts-before-capture-from-lamp.md)) |
| MBTA ArcGIS Open Data | Fare-gate entries per day on the four subway lines (Red, Orange, Blue, Green): no buses, commuter rail, ferries, or the Green Line's street-level stops, which have no gates | Weekly — Mondays 6AM ET | Everything the layer holds, its last two years (catches revisions); 2014 – 2024-09 loaded once from the MBTA's yearly archive ([0015](docs/decisions/0015-ridership-history-from-archive.md)) |
| MBTA ArcGIS Open Data | Monthly riders on every mode and line (subway, Mattapan trolley, bus and Silver Line, commuter rail, ferry, The RIDE), as reported to the National Transit Database | Weekly — Mondays 7:15AM ET | The whole layer, 2018-07 on (catches revisions) ([0018](docs/decisions/0018-ridership-for-every-mode.md)) |
| MBTA ArcGIS Open Data | Estimated commuter rail boardings per day and line | Weekly — Mondays 7:20AM ET | The whole file, 2020-06-22 on (catches revisions) ([0018](docs/decisions/0018-ridership-for-every-mode.md)) |
| MBTA ArcGIS Open Data | Every ferry trip leg: riders on and off, scheduled and actual times | Weekly — Mondays 7:30AM ET | The last year of service (the MBTA publishes months late); the whole layer, 2018-11 on, loaded once ([0018](docs/decisions/0018-ridership-for-every-mode.md)) |
| MBTA ArcGIS Open Data | Riders' trip times on the Red, Orange, and Blue Lines against a baseline, per half hour and direction (the MBTA's estimates) | Weekly — Mondays 7:05AM ET | The last 120 days of service (the MBTA publishes weeks late); the whole file, 2022 on, loaded once ([0019](docs/decisions/0019-reliability-riders-feel.md)) |
| MBTA ArcGIS Open Data | Commuter rail trains measured, on time, and canceled, per day, line, and peak or off-peak | Weekly — Mondays 7:10AM ET | The last 120 days of service; the whole file, 2016 on, loaded once ([0019](docs/decisions/0019-reliability-riders-feel.md)) |
| MBTA ArcGIS Open Data | The MBTA's monthly rider survey: overall rating, last trip, reliability, communication | Weekly — Mondays 7:25AM ET | The whole file, 2016-02 on ([0019](docs/decisions/0019-reliability-riders-feel.md)) |

### Data sources at a glance

Each kind of data has one live source, and history from an archive where the live source doesn't reach back. Every period comes from exactly one of them, so nothing downstream counts a record twice.

| Data | Live source | History | Seam | History starts |
|---|---|---|---|---|
| Alerts | MBTA API, every 15 minutes | MBTA LAMP archive, topped up weekly | Alerts the snapshots saw (2026-10-24 on, full-JSON capture) come from the API; all others from LAMP: the history before, and short alerts the snapshots missed since | 2019-09-05 |
| Subway ridership (gate entries) | ArcGIS layer (its last two years), weekly | MBTA yearly archive, loaded once into the same table | 2024-10-01 | 2014-01-01 |
| Riders by mode | ArcGIS layer (all of it), weekly | Same source | None | 2018-07-01 |
| Commuter rail riders, daily | ArcGIS file (all of it), weekly | Same source | None | 2020-06-22 |
| Ferry trips | ArcGIS layer (its last year), weekly | Same source, loaded whole once | None | 2018-11-01 |
| Subway trip times | ArcGIS file (its last 120 days), weekly | Same source, loaded whole once | None | 2022-01-01 |
| Commuter rail reliability | ArcGIS file (its last 120 days), weekly | Same source, loaded whole once | None | 2016-01-01 |
| Rider survey | ArcGIS file (all of it), weekly | Same source | None | 2016-02-01 |
| Weather | NOAA GHCN-Daily, daily | Same source, re-pulled further back once | None | 2014-01-01 |
| Routes, stops, line shapes | MBTA API | Not kept: the MBTA archives every past schedule ([0011](docs/decisions/0011-capture-every-mode.md)) | — | Current only |

Ridership is measured three ways, each for what only it can show: subway gated entries (daily, the subway only), the MBTA's monthly figures (every mode, counted alike), and commuter rail's daily estimates. Each view uses one of them; a chart that compares modes uses the monthly figures for all of them, the subway included ([0018](docs/decisions/0018-ridership-for-every-mode.md)).

**"Rail" means the subway.** In names (`rail_*` gold tables, `RAIL_ROUTES`) and on the dashboard, rail is the four subway lines: Red, Orange, Blue, and Green (the Green Line's B, C, D, and E branches). Commuter rail is always named in full, and the Mattapan trolley and the Silver Line count with every other mode.

Bronze overlaps a little on purpose, since it's append-only ([0001](docs/decisions/0001-append-only-bronze.md)): LAMP's load and the API both hold late October 2026. Silver takes each alert from one source only. Repeated snapshots (every alert each 15 minutes, two years of ridership each week) are how revisions and end times are captured; bronze bills compressed bytes, so they cost next to nothing ([0014](docs/decisions/0014-bronze-physical-storage-billing.md)).

The dbt transform runs hourly at :35. The slow-changing models (ridership, weather, shapes, stations, trip times, delay estimates, commuter rail reliability, and the rider survey) are built and tested once a day instead, in a full run after the morning ingests, which is also the only run that checks the freshness of every source but the live alerts ([0017](docs/decisions/0017-slow-changing-models-build-daily.md)).

---

## Dashboard

Dark theme; official MBTA line colors for every line-level visual, a neutral violet for everything else. Every line-colored mark also carries a text label. The header and footer credit the author and link to this repo.

Two tabs. **Subway** covers the four lines in depth, with buttons to pick lines; **All modes** sets every mode side by side, counted alike.

*Subway tab*

**Service status** — KPIs (active now, planned in 30 days, last 30 days vs prior, median duration); incidents happening now and planned work coming up, one card per incident

**Stations affected** — a transit map of the whole network: every station a dot in its line's color with the line a faint path behind them, on a dimmed base map without place names, with line ends and main hubs named, showing the stations hit right now or by planned work in the next 30 days (outlined in white, each affected stretch named at its ends, with each incident on hover; + / − / reset buttons to zoom, drag to pan, while the scroll wheel still scrolls the page; the OpenStreetMap/CARTO credit sits under the map), and the most-affected stations over the trailing 12 months

**Incidents** — incidents per week, by line, by cause and effect, median duration by cause, cause mix by line (heatmap), and how far the MBTA's first posted end times miss the all-clear; then by year: delays per year by how long they lasted, and hours per year with part of each line out of service, suspended or on shuttle buses (the MBTA's labels for the two overlap; overlapping outages count once), for every full year of alert history plus the year in progress, dimmed

**Delays riders feel** — month by month from 2022, side by side: extra minutes per trip on the Red, Orange, and Blue Lines (each rider's wait and ride against the MBTA's baseline, its estimates; slow zones count here though they rarely appeared in alerts), and the share of the MBTA's monthly survey agreeing it's reliable and satisfied overall. The trip times follow the line buttons; the Green Line has none

**Ridership** — per-line tiles: the latest published month's average entries per day vs the same month a year earlier and in 2019, the last full year before the pandemic (each tile names its month); ridership over time, switchable between the last 2 years by month, all history since 2014 by month (each month plus a trailing 12-month average that evens out the seasons, with COVID marked, the one event that moved ridership month after month), and day by day over any run of months, the last 12 to start (each day, a 7-day average, and the big days marked); ridership by alert effect (delay, suspension, shuttle) vs each line's calm days; day of week; and the days that moved ridership most (championship parades; protests from the Women's March to No Kings; the Sail Boston tall ships; the biggest snowstorms), each as entries above or below the same weekday in the weeks around it, with the busiest day and month on record; then the weather: ridership on rainy, snowy, and unusually cold/warm days vs normal-weather days, all on one scale

*All modes tab*

**All modes** — riders on every mode, from the MBTA's monthly figures: boardings per day by mode over the last 12 published months vs 2019 (one tile per mode); riders by mode month by month, switchable between boardings per day and each month as a share of the same month in 2019; weekdays, Saturdays, and Sundays against 2019 by mode (weekends came back further: the commute didn't); ferry riders per day by route, with how many departures left on time; and commuter rail by day of the week from its daily estimates, with its busiest day, beside its trains late by line from the MBTA's reliability file. Punctuality is shown wherever the MBTA publishes it for every trip; bus has none. The line buttons don't apply here

Time windows: every section covers the trailing 12 months, except delays riders feel (month by month from 2022, when the trip times begin), all modes (the last 12 months each source has published, against 2019; riders by mode shows every published month), the ridership tiles (the latest published month), ridership over time (2 years by month, for year-over-year; all history by month; or any months by day), days that moved ridership (chosen days from all history), incidents by year (every full year of alert history), and the weather (all history — storms are rare).

Days a line was fare-free are left out of every gated-entries view: with the gates open, entries don't count riders (the Blue Line, Jul 5 – Aug 4, 2024, during the Sumner Tunnel closure, counted 4–80 a day). They're kept by hand in a seed, `silver.mbta_fare_free_periods`, and flagged in `gold.rail_ridership`.

Statistics follow one rule everywhere. Volumes are averages: ridership is **average entries per day**, weekends and holidays included, because volumes add up. "Typical" values are medians: incident durations, and every baseline a comparison is made against, so a shutdown or a months-long incident can't skew them. Comparisons are like-for-like: same line, same month (so seasons and the long trend cancel), weekday-adjusted, with federal holidays left out.

Incident history counts from when alert coverage became continuous (detected as the first incident after the last 14-day gap; with the LAMP archive that's September 2019), so missing data never reads as a quiet day.

The weather charts use **% vs typical**: a day's entries vs the median for the same line, day of week, and month (federal holidays excluded), so line size, weekends, and seasons don't skew them. Each bar is the median day in its band: a line shut for most of a month has a near-zero typical that month, and its open days would swamp an average.

The alert-effect chart uses **% vs calm days** instead: a day's entries vs that line's calm days (no incident other than a station closure, which closes one stop rather than disrupting the line) in the same month, adjusted for the day of the week, over the trailing 12 months. Comparing within the month cancels seasons and the long trend; using calm days only means a shutdown never lowers its own baseline, as a plain monthly median would. Each bar is the median day, and appears once a line has 10 days of the effect and 10 calm days, in months with at least 4 calm days.

---

## Architecture

```text
MBTA Alerts API  ──┐
MBTA Routes API  ──┤
MBTA Shapes API  ──┤
MBTA Stops API   ──┤                        ┌─────────────────────────────────────────┐
NOAA GHCN-Daily  ──┼──► Cloud Run Jobs ──►  │  BigQuery                               │──► Streamlit
MBTA ArcGIS (4)  ──┤         ↑              │  bronze → silver → gold                 │
MBTA LAMP        ──┘  Cloud Scheduler       │            └─ dbt Core ─┘               │
                                            └─────────────────────────────────────────┘
```

Everything is defined in Terraform, apart from a few documented exceptions ([0005](docs/decisions/0005-terraform-only-changes.md)), and deployed by GitHub Actions on every push to `main`.

### Medallion layers

Each layer is its own BigQuery dataset, with a dev sandbox beside it for local work (`dev_bronze`, `dev_silver`, `dev_gold`; see [Development & deployment](#development--deployment)).

| Layer | Stored as | Written by | Role |
|---|---|---|---|
| `bronze` | Append-only tables (Terraform-managed, deletion-protected; [0013](docs/decisions/0013-bronze-tables-in-terraform.md)) | Ingest jobs | Raw history. Each run appends a new version of every record it saw; rows are never updated or deleted, so nothing depends on a source keeping its own history ([0001](docs/decisions/0001-append-only-bronze.md)) |
| `silver` | Views, and six tables (below) | dbt | Each source's **cleaned copy** (latest version, renamed and typed, unit conversion, QC filtering), plus steps that each do **one job** (split alerts by route or station, resolve start/end, group into incidents) |
| `gold` | Tables, rebuilt hourly (slow-changing ones daily) | dbt | Cross-source joins served to the dashboard |

| Bronze table | Grain | How it grows |
|---|---|---|
| `mbta_alerts` | alert × ingest run | The live alerts table: a 15-minute snapshot of the whole feed (every mode since 2026-10-28), each alert's full JSON — the project's own record of alerts once they end (the MBTA's LAMP archive also keeps them, less often; [roadmap](docs/roadmap.md#the-mbtas-lamp-archive)) |
| `mbta_stops` | stop × route × ingest run | Weekly snapshot of every rail station and its platforms, entrances, and nodes |
| `mbta_shapes` | shape × route × ingest run | Weekly snapshot of the path of each rail route's patterns |
| `mbta_routes` | route × ingest run | Yearly snapshot |
| `mbta_gated_entries` | service date × line × ingest run | Fare-gate entries on the four subway lines. The layer's two years re-pulled weekly; days before 2024-10-01 from the yearly archive, loaded once |
| `mbta_monthly_ridership` | month × day type × mode or line × ingest run | The whole layer re-pulled weekly, subtotals included as published ([0018](docs/decisions/0018-ridership-for-every-mode.md)) |
| `mbta_commuter_rail_boardings` | service date × line × ingest run | The whole file re-pulled weekly ([0018](docs/decisions/0018-ridership-for-every-mode.md)) |
| `mbta_ferry_trips` | trip leg × ingest run | The last year of service re-pulled weekly; the whole layer, 2018-11 on, loaded once ([0018](docs/decisions/0018-ridership-for-every-mode.md)) |
| `mbta_excess_trip_time` | service date × half hour × line × direction × ingest run | The last 120 days of service re-pulled weekly; the whole file, 2022 on, loaded once ([0019](docs/decisions/0019-reliability-riders-feel.md)) |
| `mbta_commuter_rail_reliability` | row of the file × ingest run | The last 120 days of service re-pulled weekly; the whole file, 2016 on, loaded once. A line's branches can share a day and period, so no column is unique ([0019](docs/decisions/0019-reliability-riders-feel.md)) |
| `mbta_customer_satisfaction` | survey × question × ingest run | The whole file re-pulled weekly ([0019](docs/decisions/0019-reliability-riders-feel.md)) |
| `noaa_weather` | observation date × ingest run | Last 10 days re-pulled daily (NOAA revises recent days) |
| `lamp_alerts` | alert × version × informed entity × active period × ingest run | The whole archive once, then each week the rows LAMP modified in the last two weeks ([0016](docs/decisions/0016-alerts-before-capture-from-lamp.md)) |

Silver models are named `<bronze table>__<step>`. `__base` is each source's cleaned copy, with no business rules; every other step does one job.

| Silver model | Grain | What it is |
|---|---|---|
| `mbta_alerts__base` | alert | Each alert's latest version: its JSON's fields typed, and the JSON itself (incremental table) |
| `mbta_alerts__by_route` | alert × route | Those alerts split into one row per rail route |
| `lamp_alerts__base` | alert | Each rail alert's latest version in the LAMP archive, with the same columns (incremental table) |
| `lamp_alerts__by_route` | alert × route | Those LAMP alerts split into one row per rail route |
| `mbta_alerts__resolved` | alert × route | Service-affecting alerts with their real start and end, and whether they're still in the feed: from the snapshots, or from LAMP for alerts they never saw (table) |
| `mbta_alerts__grouped` | alert × route | Each alert tagged with its incident, with readable labels and durations (gold reads this; `gold.rail_incidents` has one row per incident) (table) |
| `mbta_alerts__by_station` | alert × route × station | Which stations each alert affects, and in which direction (table) |
| `mbta_alerts__by_period` | alert × route × period | When each alert was in force: each period it posted, cut off where it stopped |
| `mbta_routes__base` | route | Each rail route and the line it belongs to |
| `mbta_stops__base` | stop × route | Every station and platform, mapped to its station, with coordinates |
| `mbta_shapes__base` | shape × route | The path of each rail route's patterns, from the latest snapshot only |
| `mbta_gated_entries__base` | service date × line | The latest published entries, so MBTA revisions win |
| `mbta_monthly_ridership__base` | month × day type × mode or line | The latest published figures, subtotals included as published |
| `mbta_commuter_rail_boardings__base` | service date × line | The latest published estimates |
| `mbta_excess_trip_time__base` | service date × half hour × line × direction | Riders' trip times against a baseline, each day's latest pull, renamed and typed |
| `mbta_commuter_rail_reliability__base` | row of the file | Trains measured, on time, and canceled, each day's latest pull; a line's branches are separate rows |
| `mbta_customer_satisfaction__base` | survey × question | The latest published survey results, seven answers from most negative to most positive |
| `mbta_ferry_trips__base` | trip leg | Every leg as of its latest pull: actual times parsed from Eastern local text, rider counts as numbers, "NA" as NULL (incremental table) |
| `noaa_weather__base` | observation date | Weather in °F and inches, failed quality checks removed, latest value |

| Gold table | Grain | Contents |
|---|---|---|
| `rail_incidents` | incident × route | One row per real-world event — the MBTA's re-posted/follow-up alerts collapsed (dashboard reads this), with how many stations it names |
| `rail_incident_stations` | incident × route × station | The stations each incident names, with coordinates and direction, for the map |
| `rail_incident_periods` | incident × route × period | When each incident was in force, with the service dates it covers: hours out of service, which days had a shuttle, what's in force now |
| `rail_stations` | station × line | Every rail station's coordinates, the map's backdrop |
| `rail_shapes` | shape × route | Each rail route's official path, for drawing the lines on the map |
| `rail_ridership` | service date × line | Gated entries, whether the line was fare-free, active incident count, the day's most severe alert effect, whether it was a calm day, and weather |
| `rail_delay_estimates` | alert × line | Each subway delay's first posted end against its all-clear, from the LAMP archive |
| `transit_ridership` | month × day type × service | Monthly riders on every service, each grouped into its mode, published subtotals left out so nothing counts twice |
| `commuter_rail_boardings` | service date × line | Estimated commuter rail boardings, for the daily commuter rail views |
| `rail_trip_times` | service date × line × service period | Riders' trip minutes against the baseline on the Red, Orange, and Blue Lines, as totals: extra minutes per trip, and riders within 5 minutes of normal |
| `commuter_rail_reliability` | service date × line × peak or off-peak | Commuter rail trains measured, on time, and canceled, branches summed per line |
| `transit_rider_satisfaction` | survey × question | The share of survey respondents answering positively, neutrally, and negatively |
| `ferry_performance` | month × ferry route | Legs, riders, days of service, and the share of departures on time (no more than 5 minutes late, the MBTA's measure) |

**Six silver models are tables, not views; everything else in silver is a view, recomputed every run** ([0010](docs/decisions/0010-silver-naming-and-materialization.md)):
- **Incremental tables:** `mbta_alerts__base`, `lamp_alerts__base`, and `mbta_ferry_trips__base`, each source's cleaned copy. Alert snapshots add ~15 GB/year to bronze (the whole feed, every mode; [0011](docs/decisions/0011-capture-every-mode.md)), and a view would re-read all of it for every model and test that uses alerts, outgrowing the free query tier within a year. The snapshot table reads only snapshots added since the last run, and the LAMP table reads bronze only after a new load, so cost stays flat; `dbt build --full-refresh` rebuilds them from bronze. Both alert tables parse their source into the same typed columns once, and the steps after them read those. The ferry table reads only loads added since the last run and replaces the service days they cover: each weekly run re-pulls a year of legs, ~2.8 million rows a year that a view would re-read every time.
- **Tables rebuilt every run:** `mbta_alerts__resolved`, `mbta_alerts__grouped`, and `mbta_alerts__by_station`. Many tests and gold models read them, and a view reruns its whole query for each reader; as tables, their logic runs once per run.

**Alert history: two sources.** Alerts seen since full-JSON capture began (2026-10-24, `alerts_raw_capture_start` in `dbt_project.yml`) come from the project's own snapshots: `bronze.mbta_alerts` holds each alert's full JSON as returned, for the whole feed (every mode since 2026-10-28), and silver keeps only rail ([0011](docs/decisions/0011-capture-every-mode.md)). Every other alert comes from the MBTA's LAMP archive (`bronze.lamp_alerts`, topped up weekly), from 2019-09-05 on: those that ended before then, and the short alerts that closed between two snapshots since ([0016](docs/decisions/0016-alerts-before-capture-from-lamp.md)). LAMP holds the same alerts with their stops and the MBTA's own close times, and it's more complete than the project's earlier pipeline, which missed many short alerts. That pipeline's shaped snapshots were deleted on 2026-11-16, as LAMP holds the same months ([0020](docs/decisions/0020-collect-broadly-show-what-is-used.md)).

**Alerts → stations.** Alerts name the stops they affect, mostly by platform and direction. `silver.mbta_alerts__by_station` unpacks that list from each alert's latest version (its full JSON, or LAMP's entities) and rolls platforms up to their station using `silver.mbta_stops__base`, one row per alert × route × station. It sits beside the alert × route models instead of changing their grain. Shuttles, suspensions, and station closures name their stations; most delays are line-wide and name none, so `gold.rail_incidents.stations_affected` is 0 for them. A few retired platforms LAMP names have no station today and are left out (model header).

**Alert end times.** An alert ends at whichever comes first: the end time the MBTA posted (an estimate, usually rounded to the hour), or when the MBTA closed it. LAMP always has the close; a snapshot has it when a run catches the alert in the few minutes it stays in the feed after closing. Otherwise a snapshot alert ends when it left the feed (midway between the last 15-minute run that saw it and the next, capped at 30 minutes after it was last seen), a few minutes after the true close ([0016](docs/decisions/0016-alerts-before-capture-from-lamp.md)). Since July 2026, 82% of alerts left the feed before their posted end.

**Alert periods.** An alert posts one or more active periods; planned work can post several (each weekend of a month, or every night for a year). An alert's start and end are its first period's, so an incident is counted and timed once. `silver.mbta_alerts__by_period` keeps every period, each cut off where the alert stopped, and `gold.rail_incident_periods` serves them to the views that run by the clock: out-of-service hours, which days had a shuttle or suspension, and what's in force now or next. Their service dates follow the MBTA's 3 AM to 3 AM day, so a weekend diversion ending at 2:59 Monday morning doesn't mark Monday. LAMP stores a final version with no periods when the MBTA closes an alert; the periods come from the latest version that has them.

**Alerts → incidents.** The MBTA often posts several alerts for one event (an update, or "delays due to an earlier disabled train at JFK/UMass"). `silver.mbta_alerts__grouped` groups them: same route, cause, effect, and station named in the header, starting within 2 hours of the incident's latest end (6 hours for "earlier"/"residual" follow-ups). Alerts that don't affect train service (notices, elevator/parking issues — `non_service_alert_effects` in `dbt_project.yml`) are excluded in `silver.mbta_alerts__resolved`; bronze keeps them.

---

## Data quality

The transform job (`transform/run.py`) runs `dbt build` then `dbt source freshness`:

- **Grain tests** — every silver model and gold table is unique on its key
- **Required fields** — keys and required columns are never NULL, checked in one query per model ([0021](docs/decisions/0021-not-null-checks-in-one-test.md))
- **Join tests** — line names are one of the four rail lines; every alert's route exists in routes
- **Range tests** — temperatures, precipitation, gated entries, and severities are physically plausible
- **Coverage** — warns if any ridership day has no weather
- **Incidents** — every incident has at least one alert and a start time
- **Unit tests** — the alert rules (end times, the 30-minute cap, the 2- and 6-hour grouping windows, what keeps incidents apart, durations of alerts announced ahead) are checked on hand-written alerts with known answers (`transform/models/silver/_silver__unit_tests.yml`), so a change that breaks a rule fails the build instead of quietly shifting the dashboard's numbers. They need BigQuery, so they run in the transform, not in CI's credential-free checks; a broken rule fails the deploy's transform run
- **Freshness** — warns, then fails the run, if an ingest job stops writing to bronze (thresholds per source in `transform/models/bronze/_bronze__sources.yml`)

A failing test skips everything downstream of it, so bad data never reaches gold. A check at warn severity flags data worth a look without stopping the run, and is emailed at most once a day ([Alerting](#alerting)). Hourly runs skip the slow-changing models, their tests, and their sources' freshness checks, which the daily full run covers ([0017](docs/decisions/0017-slow-changing-models-build-daily.md)).

---

## Alerting

Failures, warnings, and two cost guardrails email `alert_email` (`infra/variables.tf`); a run that passes cleanly sends nothing (`infra/monitoring.tf`). The billing budget emails the same account ([Cost](#cost)).

- **`<job> failed`** — any job (ingest or transform) whose execution fails. The email carries the job's own error report: the exception and traceback for an ingest job; dbt's failure summary (failed tests, stale sources, or the error) for the transform. Ingest jobs retry once, and only the final attempt reports, so a blip the retry absorbs sends nothing. While a job keeps failing, at most one email every 6 hours.
- **`transform hasn't succeeded in 3 hours`** — backstop for failures a job can't report itself (timeout, out of memory, never started). An ingest job failing that way surfaces through the transform's freshness check.
- **`transform warned`** — the transform passed, but a check at warn severity fired: a data test, or a source past its first freshness threshold. The email lists each one. A warning repeats every run until its cause is fixed, so at most one email a day.
- **`image registry is larger than expected`** — a repository passed 10 GiB, against about 1.2 GB in steady state, so the cleanup policy has stopped holding (`infra/artifact-registry.tf`). Registry storage is billed on the month's average size, so this catches growth within hours instead of at month close, which is how the October and November overruns went unnoticed ([Cost](#cost)).
- **`BigQuery billed more than expected`** — a day billed more than 26 GiB of query, against about 19.7 GiB normally; sustained, that is roughly 0.8 TiB a month of the free 1 TiB. Cost follows how many queries run, not how much they read, so a new model or test is the usual cause. Each deploy also runs one extra full transform, so several deploys in a day can cross it with nothing wrong.

The dashboard shows visitors the same thing: the dot beside "Alerts updated" is green while alerts are under 2 hours old, amber with "running behind" at 2–6 hours (hourly runs missed), and red with "may be out of date" beyond that (`serve/helpers.py`, `freshness`).

---

## Conventions

Naming, file headers, comments, docs, and commit messages follow the general [conventions](conventions/README.md), shared with other projects, plus this project's own ([docs/conventions.md](docs/conventions.md)). In short:
- **Names say the layer and source:** `bronze.<source>_<entity>`, `silver.<bronze table>__<step>`, `gold.<domain>_<entity>`.
- **Every file opens with a one-line title**, and a model's header also gives its grain and steps.
- **Explanations end with a period; titles and labels don't.**
- **Each fact lives in one place**; everything else points to it, and docs change in the same commit as the code.
- **Tools settle the formatting:** ruff, sqlfluff, `terraform fmt`, and a conventions check, all run by CI.

---

## Security & access

Each workload runs as its own service account with access granted per dataset (`infra/iam.tf`). No workload has a project-wide data or admin role.

| Service account | Runs | Access |
|---|---|---|
| `ingest-jobs` | Ingest jobs | Write `bronze`; read the `mbta-api-key` secret |
| `dbt-bigquery` | Transform job | Read `bronze`; write `silver` and `gold` |
| `serve-bigquery` | Dashboard | Read `gold` |
| `job-scheduler` | Cloud Scheduler | Start the fourteen scheduled Cloud Run jobs: thirteen ingest plus the transform (`run.invoker` on each ingest job; `run.jobsExecutorWithOverrides` on the transform, which both its triggers — `transform` hourly and `transform-full` daily — call with a `DBT_EXCLUDE` override) |
| `github-deployer` | CI/CD (GitHub Actions) | Build, push, and `terraform apply` — broad by necessity, usable only from this repo's `main` branch |

The three data workloads also hold `bigquery.jobUser` (permission to run queries), and dbt holds `bigquery.user` (permission to list datasets); neither grants data access on its own. The MBTA API key lives in Secret Manager (`infra/secrets.tf`; Terraform owns the secret, the value is added by hand). Terraform enables only the APIs the pipeline uses, and `infra/apis.tf` names the few enabled outside it that are left alone; Artifact Registry keeps the 2 newest versions of each image.

---

## Cost

The pipeline runs mostly within GCP's free tiers, at about $1.30/month (2026-12-06). Each free tier is per billing account, so any other project on the account draws on the same allowances. The one standing charge is Cloud Scheduler: $0.10/month for each job past the three free, about $1.20 for this project's 15. Query volume is dominated by BigQuery's 10 MB-per-query billing minimum, not by data size, so it follows how many queries run, not how much history there is: about 20 GiB/day, or 0.6 TiB/month of the free 1 TiB (2026-11-19, from measured runs: 790 MiB per hourly run, about 1.8 GiB for the daily one), mostly the hourly transform's data tests. Each deploy or local build runs the full transform once more, about 2 GiB, which the rest of the free tier absorbs many times over. Three choices keep it there: the slow-changing models and sources are built and checked once a day ([0017](docs/decisions/0017-slow-changing-models-build-daily.md)), each model's not-null checks are one query ([0021](docs/decisions/0021-not-null-checks-in-one-test.md)), and the alert models most tests read are tables, not views ([0010](docs/decisions/0010-silver-naming-and-materialization.md)). Cloud Run jobs use about 140,000 of the free 240,000 vCPU-seconds a month (2026-11: 139,411), mostly the 15-minute alerts snapshot and the hourly transform, which runs on one vCPU since dbt mostly waits on BigQuery. Bronze storage is billed on compressed bytes, 0.11 GiB physical against 4.9 GiB logical (2026-12-06), so the billed size sits far inside the free 10 GiB and years of snapshots stay cheap to keep ([0014](docs/decisions/0014-bronze-physical-storage-billing.md)). The image registry keeps only the 2 newest builds of each image, about 1.2 GB (2026-12-04); git holds the code for every older one (`infra/artifact-registry.tf`). Keeping 30 days of builds had instead reached 543 GB by 2026-11-16, and Artifact Registry bills on average storage across the month, so November's registry charge came to an estimated $12–18 and its whole bill to roughly $13–19 — 260–380% of this budget. That average is settled only at month close, so the threshold emails arrived at the start of December. The forecast alert had flagged the growth on 2026-11-15 and the cleanup policy ended it on 2026-11-17, but the size was recorded then as 52 GB, a tenth of what Cloud Monitoring's `repository/size` samples show, which logged a ~$54/month problem as a ~$5/month one. A **$5/month budget** on the billing account emails at 50%, 90%, 100%, 200%, and 400% of actual spend ($2.50 to $20) and when spend is forecast to pass $5. Each threshold emails once per month, the first time spend crosses it, and billing data lags a few hours, so a runaway is reported within the day, not instantly. The emails go to the billing account's admin, the same Google account `alert_email` sends failure alerts to, so every alert and all of Google's account email land in one inbox. It was created with `gcloud billing budgets`, outside Terraform, since the CI deployer has no billing access. The budget only alerts; it never stops anything.

Hard caps bound what a runaway can cost without a billing kill switch, which would stop ingest and permanently lose live alerts:

- **BigQuery: a per-query byte limit** (`maximum_bytes_billed`): 50 GiB (~$0.30) per dbt query (`transform/profiles.yml`, local builds included) and 1 GiB per dashboard query (`serve/app.py`). A query that would bill more fails before it runs; the transform's failure sends the usual email. The dbt limit is sized for the biggest query the transform can run, a full rebuild of the alerts tables from every alert snapshot, so it holds until about mid-2030 ([roadmap](docs/roadmap.md)); hourly runs read only new snapshots.
- **Dashboard: at most 2 instances** (`infra/cloud-run-services.tf`), so a traffic flood slows the site rather than multiplying the bill. Each instance takes up to 80 concurrent connections (Cloud Run's default; one per open tab).

There is deliberately no project-wide daily query cap: one was tried and refused queries far below its limit, so `infra/quotas.tf` pins the quota at Google's default ([0004](docs/decisions/0004-per-query-cost-limits.md)).

---

## Stack

| Category | Technology |
|---|---|
| Cloud | GCP (BigQuery, Cloud Run, Cloud Scheduler, Artifact Registry, Secret Manager) |
| Infrastructure | Terraform (state in GCS: `mbta-reliability-analytics-tfstate`) |
| Transformation | dbt Core 1.12 (supported through July 2027) |
| Dashboard | Streamlit |
| CI/CD | GitHub Actions, Workload Identity Federation (keyless) |
| Containerization | Docker |
| Languages | Python 3.13 (supported through October 2029), SQL (Jinja) |

---

## Project structure

```text
infra/                  Terraform — all GCP infrastructure
  main.tf               Providers + GCS state backend
  variables.tf          Project, schedules, alert email, service agents
  bigquery.tf           Datasets (incl. dev sandboxes) + bronze table schemas (single source of truth)
  cloud-run-jobs.tf     Ingest jobs (one per source) + transform job
  cloud-run-services.tf Dashboard service + tylerclifton.com domain mapping
  cloud-scheduler.tf    Cron triggers
  service-accounts.tf   One service account per workload
  iam.tf                Per-workload access
  deploy.tf             GitHub Actions deploy identity (Workload Identity Federation)
  monitoring.tf         Failure and warning alert emails
  secrets.tf            MBTA API key secret
  quotas.tf             BigQuery daily query quota, pinned at the default
  apis.tf               Enabled Google APIs
  artifact-registry.tf  Image repositories + cleanup policy
  cloud-storage.tf      Terraform state bucket
ingest/                 One shared image for every ingest job
  common/run.py         What every run shares: job name, run timestamp, logging, failure reports
  common/fetch.py       fetch(): HTTP GET that fails the job cleanly (step 1)
  common/load.py        append_to_bronze(): load into bronze (step 3)
  common/mbta_api.py    MBTA API settings: base URL, rail routes, API key
  tests/                Each job against canned API responses, plus the shared helpers
  mbta-alerts/          MBTA service alert snapshots (every 15 minutes)
  mbta-routes/          MBTA route metadata snapshots (yearly)
  mbta-stops/           MBTA station and platform snapshots (weekly)
  mbta-shapes/          MBTA line shape snapshots (weekly)
  mbta-gated-entries/       ArcGIS gated entries, the layer's two years (weekly); yearly archive on demand
  mbta-monthly-ridership/  ArcGIS monthly riders on every mode and line (weekly)
  mbta-commuter-rail-boardings/  ArcGIS daily commuter rail boardings by line (weekly)
  mbta-ferry-trips/     ArcGIS ferry trip legs, the last year (weekly); the whole layer on demand
  mbta-excess-trip-time/  ArcGIS subway trip times against a baseline, the last 120 days (weekly); the whole file on demand
  mbta-commuter-rail-reliability/  ArcGIS commuter rail trains on time and canceled, the last 120 days (weekly); the whole file on demand
  mbta-customer-satisfaction/  ArcGIS monthly rider survey (weekly)
  noaa-weather/         NOAA GHCN-Daily for Boston Logan (daily)
  lamp-alerts/          The MBTA's LAMP alerts archive, the last two weeks' changes (weekly)
transform/              dbt Core project
  run.py                Job entrypoint: dbt build + freshness, failure and warning reports
  models/bronze/        Source declarations + freshness thresholds
  models/silver/        __base cleaned copies + steps + data tests; unit tests for the alert rules
  models/gold/          Dashboard tables (rail_incidents, rail_incident_stations, rail_incident_periods, rail_stations, rail_shapes, rail_ridership, rail_delay_estimates, transit_ridership, commuter_rail_boardings, ferry_performance, rail_trip_times, commuter_rail_reliability, transit_rider_satisfaction) + tests
  seeds/                Reference tables kept by hand (fare-free periods)
  macros/               generate_schema_name, keep_latest_version, last_processed_snapshot, null_if_epoch, null_if_failed_ghcn_qc, service_date, eastern_time_from_text
  tests/                Generic tests (unique_combination, not_null_columns, accepted_range) + singular tests (rail_shapes_cover_every_route, eastern_time_from_text_reads_each_shape, ferry_times_agree_with_schedule, alert_times_carry_an_offset)
serve/                  Streamlit dashboard (app.py; pure helpers in helpers.py, tested in tests/)
scripts/build-image.sh  Build + push a component's image (used by CI/CD)
conventions/            General conventions (README.md) and their check (check.py), copied between projects
.github/workflows/      CI/CD: lint, tests, dbt parse, terraform validate; deploy on main
requirements.txt        Local environment: every component + dev tools
requirements-dev.txt    Dev tool pins (ruff, sqlfluff, pytest), shared with CI
pyproject.toml          pytest + ruff config
CLAUDE.md               Rules and pointers for AI coding sessions
docs/                   Setup, runbook, decision records, roadmap, conventions
```

---

## Development & deployment

CI (`.github/workflows/ci.yml`) runs on every push and pull request without cloud credentials: ruff + pytest for the Python, `dbt parse` + sqlfluff for the SQL, `terraform fmt` + `validate` for the infrastructure, and a check of the [conventions](conventions/README.md) a script can judge.

```bash
# Local environment (Python 3.13, as in the images; all components + dev tools)
pip install -r requirements.txt

# The same checks CI runs
ruff check ingest serve transform scripts conventions && pytest        # Python
python conventions/check.py                                            # Conventions
(cd transform && dbt parse --profiles-dir . && sqlfluff lint models)   # SQL
(cd infra && terraform fmt -check -recursive && terraform validate)    # Terraform

# Run an ingest job locally (writes to dev_bronze; see below)
PYTHONPATH=ingest python ingest/noaa-weather/main.py

# Build/test dbt models locally (gcloud application-default credentials;
# writes to dev_silver / dev_gold; see below)
cd transform && dbt build --profiles-dir . --target local

# Preview the dashboard against dev_gold in the production image
docker build -t serve:dev serve && docker run --rm -p 8601:8080 \
  -v ~/.config/gcloud:/root/.config/gcloud:ro -e GOOGLE_CLOUD_PROJECT=mbta-reliability-analytics \
  -e BQ_DATASET_ID=dev_gold serve:dev         # → http://localhost:8601

# Dry-run the dashboard's queries against gold, naming any column it reads
# that no longer exists (billed nothing; BQ_DATASET_ID=dev_gold for a local build)
python scripts/check-dashboard-queries.py

# Preview an infrastructure change against the deployed tag (the variables give
# local credentials a quota project; docs/setup.md)
cd infra && USER_PROJECT_OVERRIDE=true GOOGLE_BILLING_PROJECT=mbta-reliability-analytics \
  terraform plan -var image_tag=$(git rev-parse --short=12 origin/main)
```

Local runs never touch the live datasets. A local ingest run writes to `dev_bronze` (the same tables as bronze; rows expire after 7 days), never production bronze ([0012](docs/decisions/0012-local-ingest-writes-dev-bronze.md)); to write real bronze, run the Cloud Run job ([runbook](docs/runbook.md#run-a-job-now)). A local dbt build reads the real bronze and writes to `dev_silver` / `dev_gold`.

Before pushing a dashboard change, preview it at desktop and phone width (about 390 px), in every toggle state: a layout can hold at one width and break at the other.

To ship a change, push to `main` (below). Occasional tasks (backfills, rebuilds, renames, rollbacks) are in the [runbook](docs/runbook.md).

### Continuous deployment

A push to `main` that passes CI deploys automatically (`deploy` job in `.github/workflows/ci.yml`):

1. Build the `ingest`, `transform`, and `serve` images and tag each with the commit (first 12 characters of the SHA)
2. `terraform apply -var image_tag=<commit>` — every job and the dashboard move to that commit's images
3. Run the transform once, so model changes are live immediately
4. Dry-run the dashboard's queries against the gold it just built, so a column the dashboard names but no longer exists fails the deploy rather than a page render

GitHub authenticates to Google with **Workload Identity Federation** — a short-lived OIDC token exchanged for the `github-deployer` service account, so no keys exist anywhere. Only workflow runs on this repository's `main` branch are accepted (`infra/deploy.tf`). Rolling back is re-running the deploy for an earlier commit ([runbook](docs/runbook.md#roll-back-a-deploy)).

The deploy identity can't create itself, so `infra/deploy.tf` was applied once from a workstation (`terraform apply -var image_tag=<deployed tag>`); every apply since runs in CI.

### Terraform state

State lives in the GCS bucket `mbta-reliability-analytics-tfstate` (versioned, 30-day history; `infra/cloud-storage.tf`), configured as the backend in `infra/main.tf`. The bucket is itself managed by Terraform, so it was bootstrapped once:

1. Comment out the `backend "gcs"` block in `infra/main.tf` and `terraform apply -target=google_storage_bucket.tfstate` (state is local).
2. Restore the block and run `terraform init -migrate-state` to move the local state into the bucket.

After that, `terraform init` in `infra/` is all a new machine needs (with `gcloud auth application-default login`).
