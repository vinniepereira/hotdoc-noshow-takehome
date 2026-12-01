-- One row per distinct, usable booking event.
--
-- Cleaning rules (see NOTES.md for the reasoning):
--   * Typing, trimming and rejection happen in base_booking_events. Clinic IDs
--     are upper-cased so 'c002' and 'C002' are the same clinic.
--   * Deduplicate redelivered events. The feed sometimes sends the same event
--     twice with a new event_id and a later ingested_at. We treat two rows as
--     the same event when booking, type, occurred_at and appointment_start all
--     match, and keep the first one we received (earliest ingested_at, then
--     lowest event_id). A missing ingested_at sorts last.

with usable as (
    select * from {{ ref('base_booking_events') }}
    where reject_reason is null
),

deduplicated as (
    select
        *,
        count(*) over (
            partition by booking_id, event_type, occurred_at, appointment_start
        ) as delivery_count
    from usable
    qualify row_number() over (
        partition by booking_id, event_type, occurred_at, appointment_start
        order by ingested_at nulls last, event_id
    ) = 1
)

select
    event_id,
    booking_id,
    clinic_id,
    patient_id,
    event_type,
    event_type in ('cancelled', 'arrived', 'no_show') as is_outcome_event,
    occurred_at,
    ingested_at,
    appointment_start,
    delivery_count
from deduplicated
