-- One row per clinic. Light cleaning only: trim text, and keep one row per
-- clinic_id in case the file ever ships a duplicate (the unique test warns).

with source as (
    select * from {{ source('raw', 'clinics') }}
),

cleaned as (
    select
        trim(cast(clinic_id as varchar))   as clinic_id,
        trim(cast(clinic_name as varchar)) as clinic_name,
        trim(cast(city as varchar))        as city,
        trim(cast(state as varchar))       as state,
        trim(cast(timezone as varchar))    as timezone
    from source
    where clinic_id is not null
)

select *
from cleaned
qualify row_number() over (partition by clinic_id order by clinic_name) = 1
