-- One row per clinic. Trim text, upper-case the ID to match the events, and
-- keep only a timezone the database recognises: an invalid or missing one
-- becomes null, so the clinic's bookings drop out of the marts with a warning
-- instead of stopping the run. timezone_raw keeps what the file said.
-- If the file ever lists a clinic twice, one row is kept and the test on the
-- source (tests/source_clinic_ids_are_unique.sql) warns.

with source as (
    select * from {{ source('raw', 'clinics') }}
),

cleaned as (
    select
        nullif(upper(trim(clinic_id)), '') as clinic_id,
        nullif(trim(clinic_name), '')      as clinic_name,
        nullif(trim(city), '')             as city,
        nullif(upper(trim(state)), '')     as state,
        nullif(trim(timezone), '')         as timezone_raw
    from source
),

valid_timezones as (
    select name from pg_timezone_names()
)

select
    c.clinic_id,
    c.clinic_name,
    c.city,
    c.state,
    tz.name as timezone,
    c.timezone_raw
from cleaned as c
left join valid_timezones as tz on tz.name = c.timezone_raw
where c.clinic_id is not null
qualify row_number() over (partition by c.clinic_id order by c.clinic_name, c.timezone_raw) = 1
