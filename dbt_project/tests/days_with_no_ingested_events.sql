-- Completeness: a day between the first and last ingestion with no events at
-- all usually means the feed stopped, not that nobody booked.
{{ config(severity='warn') }}
with days as (
    select unnest(generate_series(
        min(cast(ingested_at as date)), max(cast(ingested_at as date)), interval 1 day
    ))::date as ingested_date
    from {{ ref('stg_booking_events') }}
),
loaded as (
    select distinct cast(ingested_at as date) as ingested_date
    from {{ ref('stg_booking_events') }}
)
select d.ingested_date
from days as d
left join loaded as l using (ingested_date)
where l.ingested_date is null
