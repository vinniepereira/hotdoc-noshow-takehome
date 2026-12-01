{{ config(materialized='view') }}
-- Every raw booking event, typed, with a reason when the row can't be used.
--
-- The source is read as text. try_cast turns an unparseable value into null
-- instead of failing the build, so one bad row can't stop the whole run. Rows
-- with a reject_reason go to stg_booking_events_rejected (counted by a warning
-- test); the rest go to stg_booking_events.

with source as (
    select * from {{ source('raw', 'booking_events') }}
),

typed as (
    select
        nullif(trim(event_id), '')                       as event_id,
        nullif(trim(booking_id), '')                     as booking_id,
        nullif(upper(trim(clinic_id)), '')               as clinic_id,
        nullif(trim(patient_id), '')                     as patient_id,
        nullif(lower(trim(event_type)), '')              as event_type,
        try_cast(nullif(trim(occurred_at), '') as timestamptz)       as occurred_at,
        try_cast(nullif(trim(ingested_at), '') as timestamptz)       as ingested_at,
        try_cast(nullif(trim(appointment_start), '') as timestamptz) as appointment_start,
        nullif(trim(occurred_at), '')                    as occurred_at_raw,
        nullif(trim(appointment_start), '')              as appointment_start_raw
    from source
)

select
    *,
    case
        when booking_id is null then 'missing booking_id'
        when clinic_id is null then 'missing clinic_id'
        when event_type is null then 'missing event_type'
        when occurred_at_raw is null then 'missing occurred_at'
        when occurred_at is null then 'unparseable occurred_at'
        when appointment_start_raw is not null and appointment_start is null
            then 'unparseable appointment_start'
    end as reject_reason
from typed
