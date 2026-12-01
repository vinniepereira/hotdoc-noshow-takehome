-- Clinic dimension, one row per clinic_id.
--
-- Kimball "unknown member" pattern: a clinic_id that appears in booking events
-- but not in clinics.csv still gets a row, flagged is_known_clinic = false and
-- with no timezone. That keeps fct_bookings complete (every booking joins to a
-- clinic) while making the gap visible. We use clinic_id as the key rather
-- than a surrogate key: it is stable, and nothing here needs history (SCD2).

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
)

select * from known
union all
select * from unknown
