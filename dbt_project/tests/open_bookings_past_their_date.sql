-- Bookings with no outcome more than a day after the appointment, measured
-- against the latest event in the feed. Usually a missing outcome event.
{{ config(severity='warn') }}
select booking_id, clinic_id, appointment_start_utc
from {{ ref('fct_bookings') }}
where outcome = 'open'
  and appointment_start_utc < (select max(occurred_at) from {{ ref('stg_booking_events') }}) - interval 1 day
