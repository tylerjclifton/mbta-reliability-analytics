-- A leg's two departure times are read by different code in different
-- languages: the schedule in Python at ingest, the actual time by
-- eastern_time_from_text() here, both from the same Eastern local text. Let
-- either stop reading the timezone the MBTA publishes and every delay shifts
-- by whole hours while each value still lands in a TIMESTAMP column, so
-- nothing fails — which is how the 2026-12-07 retyping would have passed
-- unnoticed had it not also broken the parse it replaced (decision 0018).
--
-- The two agreeing is what that can't fake. Across the table 0.15% of
-- comparable legs are more than an hour apart, a few hundred dated a day or
-- a month off; a timezone shift puts nearly all of a load past it. Fails
-- with one row, naming the share, when over 2% of the newest load is.
--
-- Scoped to the newest load so a bad run fails on the run that lands it,
-- not diluted by seven years of good ones. Legs the MBTA never scheduled
-- ("NA") are left out: there is nothing to compare them against.
WITH newest_load AS (
    SELECT TIMESTAMP_DIFF(actual_departure_at, scheduled_departure_at, MINUTE) AS delay_minutes
    FROM {{ ref('mbta_ferry_trips__base') }}
    QUALIFY ingested_at = MAX(ingested_at) OVER ()
)

SELECT
    COUNT(*)                                            AS legs,
    COUNTIF(delay_minutes IS NOT NULL)                  AS comparable_legs,
    COUNTIF(ABS(delay_minutes) > 60)                    AS legs_over_an_hour_off,
    SAFE_DIVIDE(COUNTIF(ABS(delay_minutes) > 60),
                COUNTIF(delay_minutes IS NOT NULL))     AS share_over_an_hour_off
FROM newest_load
HAVING SAFE_DIVIDE(COUNTIF(ABS(delay_minutes) > 60),
                   COUNTIF(delay_minutes IS NOT NULL)) > 0.02
