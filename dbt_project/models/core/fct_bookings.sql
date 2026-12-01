-- Accumulating snapshot fact: one row per booking, with its latest state.
--
-- Business rules (see NOTES.md for the reasoning):
--   * first_booked_at: earliest `booked` event. Lead time is measured from here.
--   * appointment_start_utc: the appointment_start on the latest booked or
--     rescheduled event by occurred_at (ingested_at breaks ties). We order by
--     occurred_at, not ingested_at, because some events arrive weeks late.
--   * recorded_outcome: the latest outcome event by the same ordering.
--   * outcome: recorded_outcome, except that a cancellation recorded after the
--     appointment had started counts as a no_show. Patients shouldn't be able
--     to cancel an appointment that has already started, so we treat these as
--     missed appointments. To confirm with the product team (NOTES.md).
--     Bookings with no outcome yet are 'open'. They still count as bookings.
--   * appointment_date: the appointment's calendar date in the clinic's own
--     timezone. Null when the clinic's timezone is unknown.
--   * patient_id stays in this internal layer only. It never reaches a mart.

with events as (
    select * from {{ ref('stg_booking_events') }}
),

clinics as (
    select * from {{ ref('dim_clinic') }}
),

booking_summary as (
    select
        booking_id,
        arg_min(clinic_id, occurred_at)                                  as clinic_id,
        count(distinct clinic_id)                                        as clinic_id_count,
        arg_min(patient_id, occurred_at) filter (where event_type = 'booked') as patient_id,
        min(occurred_at) filter (where event_type = 'booked')            as first_booked_at,
        arg_min(event_type, occurred_at)                                 as first_event_type,
        max(occurred_at)                                                 as last_event_at,
        count(*) filter (where event_type = 'booked')                    as booked_event_count,
        count(*) filter (where event_type = 'rescheduled')               as reschedule_count,
        count(*) filter (where is_outcome_event)                         as outcome_event_count,
        count(distinct event_type) filter (where is_outcome_event)       as distinct_outcome_count,
        sum(delivery_count - 1)                                          as redelivered_event_count
    from events
    group by booking_id
),

latest_schedule as (
    select
        booking_id,
        appointment_start as appointment_start_utc,
        occurred_at       as scheduled_at
    from events
    where event_type in ('booked', 'rescheduled')
      and appointment_start is not null
    qualify row_number() over (
        partition by booking_id
        order by occurred_at desc, ingested_at desc, event_id desc
    ) = 1
),

latest_outcome as (
    select
        booking_id,
        event_type  as outcome,
        occurred_at as outcome_at
    from events
    where is_outcome_event
    qualify row_number() over (
        partition by booking_id
        order by occurred_at desc, ingested_at desc, event_id desc
    ) = 1
)

select
    b.booking_id,
    b.clinic_id,
    b.patient_id,
    c.is_known_clinic,
    b.first_booked_at,
    s.appointment_start_utc,
    case
        when c.timezone is not null and s.appointment_start_utc is not null
            then cast(timezone(c.timezone, s.appointment_start_utc) as date)
    end                                                      as appointment_date,
    case
        when o.outcome = 'cancelled' and o.outcome_at > s.appointment_start_utc
            then 'no_show'
        when o.outcome is null then 'open'
        else o.outcome
    end                                                      as outcome,
    o.outcome                                                as recorded_outcome,
    o.outcome_at,
    coalesce(o.outcome = 'cancelled' and o.outcome_at > s.appointment_start_utc, false)
                                                             as is_cancelled_after_start,
    (epoch(s.appointment_start_utc) - epoch(b.first_booked_at)) / 86400.0
                                                             as lead_time_days,
    b.booked_event_count,
    b.reschedule_count,
    b.outcome_event_count,
    b.distinct_outcome_count,
    b.redelivered_event_count,
    b.clinic_id_count,
    s.scheduled_at > o.outcome_at                            as is_rescheduled_after_outcome,
    b.first_event_type,
    coalesce(b.last_event_at > o.outcome_at, false)          as has_events_after_outcome
from booking_summary as b
left join clinics as c using (clinic_id)
left join latest_schedule as s using (booking_id)
left join latest_outcome as o using (booking_id)
