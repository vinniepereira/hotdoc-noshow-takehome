-- The data dictionary says every timestamp is UTC in ISO 8601 with a Z
-- suffix. The source reader would quietly accept other formats (a local time
-- with no offset would be read as UTC), so check the raw text. Reads the same
-- file as the source declared in models/staging/_sources.yml.
{{ config(severity='warn') }}
{%- set pattern = "^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?Z$" %}
select event_id, occurred_at, ingested_at, appointment_start
from read_csv('../data/booking_events.csv', header = true, all_varchar = true)
where not regexp_matches(occurred_at, '{{ pattern }}')
   or not regexp_matches(ingested_at, '{{ pattern }}')
   or (appointment_start is not null and not regexp_matches(appointment_start, '{{ pattern }}'))
-- depends_on: {{ source('raw', 'booking_events') }}
