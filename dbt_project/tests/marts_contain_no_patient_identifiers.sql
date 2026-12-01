-- Privacy guard: no column in any mart, network or per clinic, may look like
-- a patient identifier. Checks the live schema, not just the model YAML.
select table_schema, table_name, column_name
from information_schema.columns
where table_catalog = current_database()
  and (table_name = 'clinic_daily_metrics' or table_schema like 'clinic\_%' escape '\')
  and lower(column_name) like '%patient%'
-- depends_on: {{ ref('clinic_daily_metrics') }}, {{ ref('clinic_mart_manifest') }}
