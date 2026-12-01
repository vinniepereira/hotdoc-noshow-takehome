-- Completeness guard: the clinic marts, stacked together, must equal the
-- network mart's rows for shareable clinics. Returns rows that are in one but
-- not the other, in either direction.
{%- set clinics = shareable_clinics() %}
with network as (
    select m.*
    from {{ ref('clinic_daily_metrics') }} as m
    join {{ ref('clinic_mart_manifest') }} as s using (clinic_id)
),

clinic_marts as (
{%- if clinics | length == 0 %}
    select * from network where false
{%- else %}
{%- for c in clinics %}
    select * from "{{ c.schema }}".clinic_daily_metrics
    {%- if not loop.last %} union all{% endif %}
{%- endfor %}
{%- endif %}
)

(select 'missing from clinic marts' as problem, * from (select * from network except all select * from clinic_marts))
union all
(select 'extra in clinic marts' as problem, * from (select * from clinic_marts except all select * from network))
-- depends_on: {{ ref('dim_clinic') }}
