{#- Fails on rows where the expression is false. Rows where it is null pass.
    column_name is accepted so the test can sit under a column for readability. -#}
{% test expression_is_true(model, expression, column_name=none) %}
select * from {{ model }} where not ({{ expression }})
{% endtest %}
