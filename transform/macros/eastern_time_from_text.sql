{% macro eastern_time_from_text(column) -%}
  {#-
    A timestamp from Eastern local time written as text, with or without
    seconds ("2026-03-31 09:45", "2018-12-13 06:50:00"); NULL for anything
    else, such as the "NA" the MBTA's ferry trips use for a missing time.

    The hour reaches 27, not 23. A trip that ends after midnight is written
    against the service day it started on, so one arriving at midnight reads
    24:00 on the day before. The time is added to the day as an offset
    rather than read as a clock face, which carries those hours into the
    following day; ingest reads the same text the same way
    (ingest/mbta-ferry-trips/main.py). Minutes and seconds are bounded, so
    nonsense like 16:60 is NULL and not a date rolled days on.

    Every part is cut with the whole shape, capturing one group of it, so
    text that doesn't match leaves each part NULL and the timestamp with it.

    Usage:
      {{ eastern_time_from_text('actual_departure') }} AS actual_departure_at

    Compiles to, with each <part> that shape capturing the part named:
      TIMESTAMP(
          DATETIME_ADD(
              DATETIME(SAFE.PARSE_DATE('%Y-%m-%d', <day>)),
              INTERVAL (3600 * <hour> + 60 * <minute> + COALESCE(<second>, 0)) SECOND
          ),
          'America/New_York'
      )
  -#}
  TIMESTAMP(
      DATETIME_ADD(
          DATETIME(SAFE.PARSE_DATE('%Y-%m-%d', REGEXP_EXTRACT({{ column }},
              r'^(\d{4}-\d{2}-\d{2}) (?:[01]\d|2[0-7]):[0-5]\d(?::[0-5]\d)?$'))),
          INTERVAL (
                3600 * CAST(REGEXP_EXTRACT({{ column }},
                    r'^\d{4}-\d{2}-\d{2} ([01]\d|2[0-7]):[0-5]\d(?::[0-5]\d)?$') AS INT64)
              +   60 * CAST(REGEXP_EXTRACT({{ column }},
                    r'^\d{4}-\d{2}-\d{2} (?:[01]\d|2[0-7]):([0-5]\d)(?::[0-5]\d)?$') AS INT64)
              + COALESCE(CAST(REGEXP_EXTRACT({{ column }},
                    r'^\d{4}-\d{2}-\d{2} (?:[01]\d|2[0-7]):[0-5]\d:([0-5]\d)$') AS INT64), 0)
          ) SECOND
      ),
      '{{ var("local_timezone") }}'
  )
{%- endmacro %}
