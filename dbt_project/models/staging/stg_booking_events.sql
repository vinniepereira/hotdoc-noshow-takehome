-- One row per distinct booking event.
--
-- Cleaning rules (see NOTES.md for the reasoning):
--   * Cast timestamps explicitly to UTC timestamptz, so we don't rely on CSV
--     type sniffing for a dataset we haven't seen.
--   * Normalise event_type to lower case without surrounding spaces.
--   * Deduplicate redelivered events. The feed sometimes sends the same event
--     twice with a new event_id and a later ingested_at. We treat two rows as
--     the same event when booking, type, occurred_at and appointment_start all
--     match, and keep the first one we received.

with source as (
    select * from {{ source('raw', 'booking_events') }}
),

typed as (
    select
        trim(cast(event_id as varchar))                 as event_id,
        trim(cast(booking_id as varchar))               as booking_id,
        trim(cast(clinic_id as varchar))                as clinic_id,
        nullif(trim(cast(patient_id as varchar)), '')   as patient_id,
        lower(trim(cast(event_type as varchar)))        as event_type,
        cast(occurred_at as timestamptz)                as occurred_at,
        cast(ingested_at as timestamptz)                as ingested_at,
        cast(appointment_start as timestamptz)          as appointment_start
    from source
    where booking_id is not null
),

deduplicated as (
    select
        *,
        count(*) over (
            partition by booking_id, event_type, occurred_at, appointment_start
        ) as delivery_count
    from typed
    qualify row_number() over (
        partition by booking_id, event_type, occurred_at, appointment_start
        order by ingested_at, event_id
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
