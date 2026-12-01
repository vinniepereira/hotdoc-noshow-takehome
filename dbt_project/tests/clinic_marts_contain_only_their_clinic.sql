-- Leakage guard: every row in a clinic's sharing mart must belong to that
-- clinic. Any row returned here is data shared with the wrong clinic.
{%- set clinics = shareable_clinics() %}
{%- if clinics | length == 0 %}
select 1 as no_clinics where false
{%- else %}
{%- for c in clinics %}
select {{ sql_string(c.clinic_id) }} as mart_owner, clinic_id as row_clinic_id, appointment_date
from "{{ c.schema }}".clinic_daily_metrics
where clinic_id is distinct from {{ sql_string(c.clinic_id) }}
{%- if not loop.last %}
union all
{%- endif %}
{%- endfor %}
{%- endif %}
-- depends_on: {{ ref('clinic_mart_manifest') }}, {{ ref('dim_clinic') }}
