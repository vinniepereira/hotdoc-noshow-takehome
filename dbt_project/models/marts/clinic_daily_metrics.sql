{{ config(post_hook="{{ create_clinic_marts(this) }}") }}
-- depends_on: {{ ref('dim_clinic') }}  (read by the post-hook that builds the clinic marts)

-- Network-wide product mart: one row per clinic per local appointment date.
-- This is the contract in README.md. The per-clinic sharing marts are copies
-- of this table split by clinic (see macros/create_clinic_marts.sql).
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
    round(
        count(*) filter (where outcome = 'no_show')
        / nullif(count(*) filter (where outcome in ('arrived', 'no_show')), 0),
        4
    )                                                as no_show_rate,
    round(avg(lead_time_days), 2)                    as avg_lead_time_days
from bookings
group by clinic_id, appointment_date
