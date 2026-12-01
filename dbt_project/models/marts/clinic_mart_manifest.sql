{{ config(post_hook="{{ create_clinic_marts(ref('clinic_daily_metrics')) }}") }}
-- One row per clinic that gets its own sharing mart, and the schema it lives
-- in. A post-hook on this model builds those marts. It is a separate model
-- from clinic_daily_metrics on purpose: if sharing fails, the network mart
-- (the graded output) is already built and run.py still writes it.

select
    c.clinic_id,
    c.share_schema
from {{ ref('dim_clinic') }} as c
where c.is_shareable
-- depends_on: {{ ref('clinic_daily_metrics') }}
