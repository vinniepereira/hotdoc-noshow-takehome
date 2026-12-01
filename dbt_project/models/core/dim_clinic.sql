-- Clinic dimension, one row per clinic_id.
--
-- Kimball "unknown member" pattern: a clinic_id that appears in booking events
-- but not in clinics.csv still gets a row, flagged is_known_clinic = false and
-- with no timezone. That keeps fct_bookings complete (every booking joins to a
-- clinic) while making the gap visible. We use clinic_id as the key rather
-- than a surrogate key: it is stable, and nothing here needs history (SCD2).
--
-- share_schema is the schema that holds the clinic's sharing mart. It is
-- built from the ID with anything other than letters and digits replaced, so
-- an unusual ID can't break the build. is_shareable is false when the clinic
-- is unknown, has no valid timezone, or its schema name would collide with
-- another clinic's; those clinics get no sharing mart and a warning.

with known as (
    select
        clinic_id,
        clinic_name,
        city,
        state,
        timezone,
        true as is_known_clinic
    from {{ ref('stg_clinics') }}
),

unknown as (
    select distinct
        e.clinic_id,
        'Unknown clinic'      as clinic_name,
        cast(null as varchar) as city,
        cast(null as varchar) as state,
        cast(null as varchar) as timezone,
        false                 as is_known_clinic
    from {{ ref('stg_booking_events') }} as e
    left join known as k using (clinic_id)
    where k.clinic_id is null
),

clinics as (
    select * from known
    union all
    select * from unknown
),

with_schema as (
    select
        *,
        'clinic_' || lower(regexp_replace(clinic_id, '[^A-Za-z0-9]', '_', 'g')) as share_schema
    from clinics
)

select
    *,
    is_known_clinic
        and timezone is not null
        and count(*) filter (where is_known_clinic) over (partition by share_schema) = 1
        as is_shareable
from with_schema
