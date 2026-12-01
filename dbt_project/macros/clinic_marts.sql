{#
  Per-clinic sharing marts.

  Each known clinic gets its own schema, clinic_<id>, holding a physical copy of
  its rows from the network mart. In production (BigQuery) the same pattern
  becomes one dataset per clinic, shared through Analytics Hub, so the access
  boundary is a whole dataset rather than a filter on a shared table.

  The list of clinics comes from dim_clinic at run time, so a new clinic gets
  a mart on the next run with no code change, and a clinic that leaves has its
  schema dropped.

  These relations are created by a post-hook, so they sit outside dbt's DAG.
  The tests in tests/clinic_marts_*.sql cover them instead.
#}

{% macro clinic_mart_schema(clinic_id) -%}
    {%- if not modules.re.fullmatch('[A-Za-z0-9_]+', clinic_id) -%}
        {{ exceptions.raise_compiler_error("clinic_id " ~ clinic_id ~ " is not safe to use in a schema name") }}
    {%- endif -%}
    clinic_{{ clinic_id | lower }}
{%- endmacro %}


{% macro known_clinic_ids() -%}
    {%- if not execute -%}{{ return([]) }}{%- endif -%}
    {%- set rows = run_query(
        "select clinic_id from " ~ ref('dim_clinic') ~ " where is_known_clinic order by clinic_id"
    ) -%}
    {{ return(rows.columns[0].values() | list) }}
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

    {%- set wanted = [] -%}
    {%- for clinic_id in known_clinic_ids() -%}
        {%- set schema = clinic_mart_schema(clinic_id) -%}
        {%- do wanted.append(schema) -%}
        {%- do run_query("create schema if not exists " ~ schema) -%}
        {%- do run_query(
            "create or replace table " ~ schema ~ ".clinic_daily_metrics as "
            ~ "select * from " ~ network_mart ~ " where clinic_id = '" ~ clinic_id ~ "'"
        ) -%}
    {%- endfor -%}

    {#- Offboarding: drop marts for clinics that are no longer known. -#}
    {%- for schema in existing_clinic_mart_schemas() -%}
        {%- if schema not in wanted -%}
            {%- do run_query("drop schema " ~ schema ~ " cascade") -%}
        {%- endif -%}
    {%- endfor -%}

    {{ log("Created " ~ wanted | length ~ " clinic marts", info=true) }}
    {{ return('') }}
{% endmacro %}
