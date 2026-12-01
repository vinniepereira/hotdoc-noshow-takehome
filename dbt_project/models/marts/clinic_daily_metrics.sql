-- Network-wide product mart: one row per clinic per local appointment date.
-- This is the contract in README.md. The per-clinic sharing marts are copies
-- of this table split by clinic (see clinic_mart_manifest and
-- macros/clinic_marts.sql). Values keep full precision here; run.py rounds
-- them when it writes the CSV.
--
-- Only bookings we can place on a clinic's calendar are included: the clinic
-- must be known (so we have its timezone) and the booking must have an
-- appointment time. Excluded bookings are counted by a warning test.

with bookings as (
    select *
    from {{ ref('fct_bookings') }}
    where appointment_date is not null
)

select
    clinic_id,
    appointment_date,
    count(*)                                         as total_bookings,
    count(*) filter (where outcome = 'cancelled')    as cancelled,
    count(*) filter (where outcome = 'arrived')      as attended,
    count(*) filter (where outcome = 'no_show')      as no_shows,
    count(*) filter (where outcome = 'no_show')
        / nullif(count(*) filter (where outcome in ('arrived', 'no_show')), 0)
                                                     as no_show_rate,
    avg(lead_time_days)                              as avg_lead_time_days
from bookings
group by clinic_id, appointment_date
