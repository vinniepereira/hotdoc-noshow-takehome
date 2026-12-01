-- Completeness guard: the clinic marts, stacked together, must equal the
-- network mart's rows for known clinics. Returns rows that are in one but not
-- the other, in either direction.
{%- set clinic_ids = known_clinic_ids() %}
with network as (
    select m.*
    from {{ ref('clinic_daily_metrics') }} as m
    join {{ ref('dim_clinic') }} as c using (clinic_id)
    where c.is_known_clinic
),

clinic_marts as (
{%- if clinic_ids | length == 0 %}
    select * from network where false
{%- else %}
{%- for clinic_id in clinic_ids %}
    select * from {{ clinic_mart_schema(clinic_id) }}.clinic_daily_metrics
    {%- if not loop.last %} union all{% endif %}
{%- endfor %}
{%- endif %}
)

(select 'missing from clinic marts' as problem, * from (select * from network except all select * from clinic_marts))
union all
(select 'extra in clinic marts' as problem, * from (select * from clinic_marts except all select * from network))
