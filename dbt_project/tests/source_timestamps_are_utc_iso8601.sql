-- The data dictionary says every timestamp is UTC in ISO 8601 with a Z
-- suffix. try_cast would quietly accept other formats (a local time with no
-- offset would be read as UTC), so check the raw text.
{{ config(severity='warn') }}
{%- set pattern = "^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?Z$" %}
select event_id, occurred_at, ingested_at, appointment_start
from {{ source('raw', 'booking_events') }}
where not regexp_matches(trim(occurred_at), '{{ pattern }}')
   or not regexp_matches(trim(ingested_at), '{{ pattern }}')
   or (nullif(trim(appointment_start), '') is not null
       and not regexp_matches(trim(appointment_start), '{{ pattern }}'))
