{% macro generate_master_entity_id(source_id_1, source_id_2) %}
    TO_HEX(SHA256(CONCAT(
        COALESCE(CAST({{ source_id_1 }} AS STRING), ''),
        '|',
        COALESCE(CAST({{ source_id_2 }} AS STRING), '')
    )))
{% endmacro %}
