-- Quarantine: raw events the model can't use, with the reason. Nothing here
-- reaches a mart. The warning test on this model counts them on every build.
select
    event_id,
    booking_id,
    clinic_id,
    event_type,
    occurred_at_raw,
    appointment_start_raw,
    reject_reason
from {{ ref('base_booking_events') }}
where reject_reason is not null
