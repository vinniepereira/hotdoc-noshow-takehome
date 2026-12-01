-- Latency: events received more than 7 days after they happened. The model
-- handles them (it orders by occurred_at and rebuilds in full), but each one
-- restates a day that clinics may already have seen.
{{ config(severity='warn') }}
select event_id, booking_id, event_type, occurred_at, ingested_at,
       ingested_at - occurred_at as lag
from {{ ref('stg_booking_events') }}
where ingested_at > occurred_at + interval 7 day
