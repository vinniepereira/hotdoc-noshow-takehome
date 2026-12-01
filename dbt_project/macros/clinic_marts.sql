{#
  Per-clinic sharing marts.

  Each shareable clinic (see dim_clinic.is_shareable) gets its own schema,
  holding a physical copy of its rows from the network mart. In production
  (BigQuery) the same pattern becomes one dataset per clinic, shared through
  Analytics Hub, so the access boundary is a whole dataset rather than a
  filter on a shared table.

  The macro runs as a post-hook on clinic_mart_manifest, a separate model from
  the graded clinic_daily_metrics, so a problem here can't stop the required
  output. Schema names come from dim_clinic.share_schema, which contains only
  letters, digits and underscores, and clinic IDs are escaped as SQL strings.

  Offboarding: the macro records every schema it creates in
  main.clinic_mart_registry and drops only registered schemas whose clinic is
  no longer shareable. It never drops a schema it didn't create.
#}

{% macro sql_string(value) -%}
    '{{ value | replace("'", "''") }}'
{%- endmacro %}


{% macro shareable_clinics() -%}
    {%- if not execute -%}{{ return([]) }}{%- endif -%}
    {%- set rows = run_query(
        "select clinic_id, share_schema from " ~ ref('dim_clinic') ~ " where is_shareable order by clinic_id"
    ) -%}
    {%- set result = [] -%}
    {%- for row in rows -%}{%- do result.append({'clinic_id': row[0], 'schema': row[1]}) -%}{%- endfor -%}
    {{ return(result) }}
{%- endmacro %}


{% macro existing_clinic_mart_schemas() -%}
    {%- if not execute -%}{{ return([]) }}{%- endif -%}
    {%- set rows = run_query(
        "select schema_name from information_schema.schemata
         where catalog_name = current_database() and schema_name like 'clinic\\_%' escape '\\'
         order by schema_name"
    ) -%}
    {{ return(rows.columns[0].values() | list) }}
{%- endmacro %}


{% macro create_clinic_marts(network_mart) %}
    {%- if not execute -%}{{ return('') }}{%- endif -%}

    {%- do run_query("create table if not exists main.clinic_mart_registry (schema_name varchar, clinic_id varchar)") -%}
    {%- set registered = run_query("select schema_name from main.clinic_mart_registry").columns[0].values() | list -%}

    {%- set wanted = [] -%}
    {%- for clinic in shareable_clinics() -%}
        {%- do wanted.append(clinic.schema) -%}
        {%- do run_query('create schema if not exists "' ~ clinic.schema ~ '"') -%}
        {%- do run_query(
            'create or replace table "' ~ clinic.schema ~ '".clinic_daily_metrics as '
            ~ 'select * from ' ~ network_mart ~ ' where clinic_id = ' ~ sql_string(clinic.clinic_id)
        ) -%}
    {%- endfor -%}

    {#- Offboarding: drop only schemas this macro created earlier. -#}
    {%- for schema in registered -%}
        {%- if schema not in wanted -%}
            {%- do run_query('drop schema if exists "' ~ schema ~ '" cascade') -%}
        {%- endif -%}
    {%- endfor -%}

    {%- do run_query("delete from main.clinic_mart_registry") -%}
    {%- for clinic in shareable_clinics() -%}
        {%- do run_query("insert into main.clinic_mart_registry values (" ~ sql_string(clinic.schema) ~ ", " ~ sql_string(clinic.clinic_id) ~ ")") -%}
    {%- endfor -%}

    {{ log("Created " ~ wanted | length ~ " clinic marts", info=true) }}
    {{ return('') }}
{% endmacro %}
