-- Every shareable clinic has exactly one mart schema, and no clinic_* schema
-- exists for any other clinic (for example one that has left, or one created
-- by hand).
{%- set expected = [] %}
{%- for c in shareable_clinics() %}{% do expected.append(c.schema) %}{% endfor %}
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
-- depends_on: {{ ref('clinic_mart_manifest') }}, {{ ref('dim_clinic') }}
