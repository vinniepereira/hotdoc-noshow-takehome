-- Every known clinic has exactly one mart schema, and no schema exists for a
-- clinic we don't know (for example one that has left).
{%- set expected = [] %}
{%- for clinic_id in known_clinic_ids() %}{% do expected.append(clinic_mart_schema(clinic_id)) %}{% endfor %}
{%- set actual = existing_clinic_mart_schemas() %}
select 'missing' as problem, schema_name
from (values {% for s in expected %}('{{ s }}'){% if not loop.last %}, {% endif %}{% else %}(null){% endfor %}) as t(schema_name)
where schema_name is not null
  and schema_name not in ({% for s in actual %}'{{ s }}'{% if not loop.last %}, {% endif %}{% else %}''{% endfor %})
union all
select 'unexpected' as problem, schema_name
from (values {% for s in actual %}('{{ s }}'){% if not loop.last %}, {% endif %}{% else %}(null){% endfor %}) as t(schema_name)
where schema_name is not null
  and schema_name not in ({% for s in expected %}'{{ s }}'{% if not loop.last %}, {% endif %}{% else %}''{% endfor %})
-- depends_on: {{ ref('clinic_daily_metrics') }}, {{ ref('dim_clinic') }}
