-- Every time the alerts API publishes carries its UTC offset
-- ("2026-12-02T08:58:02-05:00"), so TIMESTAMP() reads the instant the MBTA
-- meant. Dropped, that same call would read the text as Eastern written
-- without one — five hours off, silently, because every value still lands in
-- a TIMESTAMP column and no row is lost. This is the ferry's 2026-12-07
-- failure on the project's largest source, and the offset is the whole of
-- what stands between them. Fails with one row per time carrying none.
--
-- The API's "not set" placeholder carries one too (the epoch written in
-- Eastern, "1969-12-31T19:00:00-05:00"), so it needs no exception here;
-- null_if_epoch() is what turns it into NULL. A field the API omits comes
-- back absent rather than offsetless, and is not a missing offset.
--
-- Scoped to the week: a feed that changed shape shows it in what it posts
-- now, and re-reading every snapshot is the expensive way to learn it.
WITH recent AS (
    SELECT alert_json
    FROM {{ ref('mbta_alerts__base') }}
    WHERE last_seen_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
),

published AS (
    SELECT
        'created_at' AS field,
        JSON_VALUE(alert_json, '$.attributes.created_at') AS published_at
    FROM recent
    UNION ALL
    SELECT
        'updated_at' AS field,
        JSON_VALUE(alert_json, '$.attributes.updated_at') AS published_at
    FROM recent
    UNION ALL
    SELECT
        'closed_timestamp' AS field,
        JSON_VALUE(alert_json, '$.attributes.closed_timestamp') AS published_at
    FROM recent
    UNION ALL
    SELECT
        'active_period.start' AS field,
        JSON_VALUE(period, '$.start') AS published_at
    FROM recent, UNNEST(JSON_QUERY_ARRAY(alert_json, '$.attributes.active_period')) AS period
    UNION ALL
    SELECT
        'active_period.end' AS field,
        JSON_VALUE(period, '$.end') AS published_at
    FROM recent, UNNEST(JSON_QUERY_ARRAY(alert_json, '$.attributes.active_period')) AS period
)

SELECT
    field,
    published_at
FROM published
WHERE published_at IS NOT NULL
    AND NOT REGEXP_CONTAINS(published_at, r'(Z|[+-]\d{2}:\d{2})$')
