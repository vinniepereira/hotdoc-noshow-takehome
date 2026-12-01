-- Leakage guard: every row in clinic_<id>.clinic_daily_metrics must belong to
-- clinic <id>. Any row returned here is data shared with the wrong clinic.
{%- set clinic_ids = known_clinic_ids() %}
{%- if clinic_ids | length == 0 %}
select 1 as no_clinics where false
{%- else %}
{%- for clinic_id in clinic_ids %}
select '{{ clinic_id }}' as mart_owner, clinic_id as row_clinic_id, appointment_date
from {{ clinic_mart_schema(clinic_id) }}.clinic_daily_metrics
where clinic_id is distinct from '{{ clinic_id }}'
{%- if not loop.last %}
union all
{%- endif %}
{%- endfor %}
{%- endif %}
-- depends_on: {{ ref('clinic_daily_metrics') }}, {{ ref('dim_clinic') }}
