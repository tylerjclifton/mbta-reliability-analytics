-- Every shape eastern_time_from_text() has to read, and the ones it has to
-- refuse. Fails with one row per case read wrong. Reads no table: the cases
-- are literals, so this costs nothing and guards the macro itself rather
-- than the data, including the hour past 23 that no actual time carries yet
-- (the MBTA writes one only in a scheduled arrival, read by
-- ingest/mbta-ferry-trips/main.py).
WITH cases AS (
    SELECT * FROM UNNEST([
        -- Eastern local text, in both precisions the MBTA publishes.
        STRUCT('2026-03-31 09:45' AS published, TIMESTAMP '2026-03-31 13:45:00+00' AS expected),
        STRUCT('2018-12-13 06:50:00' AS published, TIMESTAMP '2018-12-13 11:50:00+00' AS expected),
        -- A trip ending after midnight, written against the day it began.
        STRUCT('2026-06-06 24:00' AS published, TIMESTAMP '2026-06-07 04:00:00+00' AS expected),
        STRUCT('2026-06-06 27:59' AS published, TIMESTAMP '2026-06-07 07:59:00+00' AS expected),
        -- A time the MBTA never published, and no time at all.
        STRUCT('NA' AS published, CAST(NULL AS TIMESTAMP) AS expected),
        STRUCT(CAST(NULL AS STRING) AS published, CAST(NULL AS TIMESTAMP) AS expected),
        -- Refused rather than rolled days on: past the hour a service day
        -- reaches, past 59 minutes, and a day that doesn't exist.
        STRUCT('2026-06-06 28:00' AS published, CAST(NULL AS TIMESTAMP) AS expected),
        STRUCT('2026-06-06 16:60' AS published, CAST(NULL AS TIMESTAMP) AS expected),
        STRUCT('2026-02-30 10:00' AS published, CAST(NULL AS TIMESTAMP) AS expected)
    ])
),

read AS (
    SELECT
        published,
        expected,
        {{ eastern_time_from_text('published') }} AS read_as
    FROM cases
)

SELECT
    published,
    expected,
    read_as
FROM read
WHERE read_as IS DISTINCT FROM expected
