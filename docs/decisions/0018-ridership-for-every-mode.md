# 0018 — Ridership for every mode from the MBTA's monthly figures; ferry trips with their times

**Status:** Accepted · **Date:** 2026-11-13

## Context
The dashboard's ridership is gated station entries on the four subway lines ([0015](0015-ridership-history-from-archive.md)). The MBTA also runs the Mattapan trolley, buses (the Silver Line among them), commuter rail, ferries, and The RIDE (paratransit). What its open data portal publishes for those, checked 2026-11-13:

| Dataset | Grain | Coverage |
|---|---|---|
| Monthly Ridership by Mode and Line | month × day type (weekday, Saturday, Sunday, total) × mode or line | 2018-07 on, every mode, updated monthly |
| Ferry Daily Ridership by Trip, Route, and Stop | trip leg, with riders on and off and the scheduled and actual departure and arrival | 2018-11 on, updated irregularly (through 2026-03-31 on 2026-11-13) |
| Commuter Rail Ridership by Service Date and Line | service date × line, estimates | Last updated 2026-07 |
| Bus Ridership by Trip, Season, Route, Line, and Stop | seasonal averages | No daily or monthly series |

The monthly figures are what the MBTA reports to the National Transit Database: unlinked trips, so a ride with a transfer counts twice, and subway riders count whether or not they pass a gate. Its subway numbers run higher than gated entries (in Sep 2026, the Blue Line's weekday average was 55,781 against ~36,000 entries) and don't compare with them. Some of its rows are subtotals of others: Heavy Rail is Red + Orange + Blue, Light Rail is Green + Mattapan, All Bus is Bus + Silver Line (plus private-carrier and trackless-trolley routes, both now zero), and the "Total" day type is the other three together.

Options rejected:
- **Daily bus and commuter rail ridership now.** Bus has no daily series at all. Commuter rail's daily estimates arrive months late and belong with its reliability, which the project doesn't measure yet ([roadmap](../roadmap.md)).
- **Folding the monthly figures into `rail_ridership`.** They count differently, so the subway would carry two numbers that disagree.

## Decision
- Two weekly ingest jobs:
  - `ingest-mbta-monthly-ridership` pulls the whole monthly layer each run (~5,000 rows) into `bronze.mbta_monthly_ridership`, so revised months are captured.
  - `ingest-mbta-ferry-trips` re-pulls the last year of service each run (`LOOKBACK_DAYS`, default 365) into `bronze.mbta_ferry_trips`, so months published late or revised are captured without re-reading all ~400,000 rows. The whole layer was loaded once with `LOOKBACK_DAYS=4000`.
- Bronze keeps both as published. The monthly subtotals stay, and silver keeps only the rows that don't overlap, so no rider is counted twice. The ferry's text values (actual times, rider counts, "NA" for missing, negative riders off) stay text, and silver types them.
- Gated entries remain the subway's daily ridership. Riders by mode is a separate, monthly view, labeled as unlinked trips.

## Consequences
- Ridership covers every mode the MBTA runs: subway daily (gated entries), every mode monthly, and ferries by trip.
- The ferry has a reliability measure, its departures and arrivals against schedule, beside the subway's alerts.
- Bronze grows by ~265,000 rows a year from the monthly layer and up to ~2.8 million from the ferry's re-pulled year (~53,000 trip legs a year of service × 52 runs). Billed on compressed bytes, that costs cents ([0014](0014-bronze-physical-storage-billing.md)). Silver must read only each period's latest load, not every load.
- Ferry data runs months behind; the dashboard says through when.
- Commuter rail daily ridership and lateness stay on the roadmap, to be taken up together.

## History
- **2026-11-14:** daily commuter rail ridership was added after all, as `ingest-mbta-commuter-rail-boardings` into `bronze.mbta_commuter_rail_boardings` (the whole file, ~25,000 rows, each week). It's small, and it shows what the monthly figures can't: the busiest commuter rail day since 2020 is the 2024 Celtics parade (158K boardings against ~100K on a weekday), and the hybrid-work week (Tuesday and Wednesday ~105K, Monday and Friday ~94K in 2025). Commuter rail lateness stays on the roadmap.
- **2026-11-14:** the ridership tables were named for what they count, since the monthly figures include the subway and names by mode would overlap: `bronze.mbta_gated_entries` (was `mbta_ridership`), `bronze.mbta_monthly_ridership` (was `mbta_mode_ridership`), and `bronze.mbta_commuter_rail_boardings` (was `mbta_commuter_rail_ridership`); their jobs and silver models follow. The rule for using them, **one source per view**: subway-only views use gated entries, cross-mode views use the monthly figures for every mode (the subway included), and daily commuter rail views use its estimates. No chart mixes two.
- **2026-11-14:** the dashboard's "Riding the MBTA" section reads them, through `gold.transit_ridership`, `gold.commuter_rail_boardings`, and `gold.ferry_performance`. A ferry departure is on time when it leaves no more than 5 minutes after schedule, the MBTA's own measure: computed that way, the project's figures match the MBTA's published ferry reliability within about a point on every route in 2024–25. Counting arrivals too would not (Lynn's boats leave on time but land past tight scheduled arrivals: 99% vs 75%). Bus reliability isn't measured: the project takes only monthly bus riders.
- **2026-11-14:** commuter rail punctuality now loads from the MBTA's own reliability file, every train by line and day back to 2016, not from alert text ([0019](0019-reliability-riders-feel.md)).
- **2026-12-09:** the MBTA retyped the ferry layer's `mbta_sched_departure` and `mbta_sched_arrival` from `esriFieldTypeDate` (epoch milliseconds) to `esriFieldTypeString`, publishing them as Eastern local text in the shape the actual times already used, and republished with five further months of service. So the Decision above now holds for every published time except where bronze types it: the scheduled times are text too, but **ingest** reads them, not silver, because bronze declares those two columns TIMESTAMP and its types belong to Terraform ([0013](0013-bronze-tables-in-terraform.md)). Reading them as epoch milliseconds would not have failed — `pd.to_datetime(unit='ms')` falls back to parsing a string and labels Eastern as UTC, four hours off, every value still a valid timestamp — so the job refuses a scheduled time that is neither a time nor "NA" rather than loading it as NULL ([runbook](../runbook.md#when-an-ingest-job-says-a-source-changed-shape)). The text also carries the transit service day: an arrival scheduled for midnight is written `24:00` on the day before it, and the hour reaches 27, so both readings add the time to the day as an offset instead of reading a clock face. `ferry_times_agree_with_schedule` now fails a load whose scheduled and actual departures stop agreeing, which is what a timezone shift on either one breaks and nothing else did: a four-hour shift lands on the inclusive edge of `ferry_performance`'s plausibility window, so the dashboard would have shown the fleet at 0% on time rather than anything failing.
