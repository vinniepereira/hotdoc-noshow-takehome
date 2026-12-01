-- Every datable booking is counted exactly once in the mart.
with fct as (
    select count(*) as n from {{ ref('fct_bookings') }} where appointment_date is not null
),
mart as (
    select coalesce(sum(total_bookings), 0) as n from {{ ref('clinic_daily_metrics') }}
)
select fct.n as fct_bookings, mart.n as mart_bookings
from fct, mart
where fct.n <> mart.n
