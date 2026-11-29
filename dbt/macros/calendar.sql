{% macro next_month(expression) -%}
  {%- if target.type == 'duckdb' -%}
    cast(({{ expression }}) + interval '1 month' as date)
  {%- else -%}
    date_add('month', 1, {{ expression }})
  {%- endif -%}
{%- endmacro %}

{% macro snapshot_id(dataset) -%}
  {%- set value = var('snapshots')[dataset] -%}
  {%- if not modules.re.fullmatch('[a-zA-Z0-9_-]+', value) -%}
    {{ exceptions.raise_compiler_error('Invalid snapshot_id for ' ~ dataset) }}
  {%- endif -%}
  '{{ value }}'
{%- endmacro %}

{% macro logical_run_date() -%}
  {%- set value = var('run_date') -%}
  {%- if not modules.re.fullmatch('[0-9]{4}-[0-9]{2}-[0-9]{2}', value) -%}
    {{ exceptions.raise_compiler_error('run_date must be YYYY-MM-DD') }}
  {%- endif -%}
  cast('{{ value }}' as date)
{%- endmacro %}

{% macro analysis_start() -%}
  {%- set value = var('analysis_start') -%}
  {%- if not modules.re.fullmatch('[0-9]{4}-[0-9]{2}-[0-9]{2}', value) -%}
    {{ exceptions.raise_compiler_error('analysis_start must be YYYY-MM-DD') }}
  {%- endif -%}
  cast('{{ value }}' as date)
{%- endmacro %}
