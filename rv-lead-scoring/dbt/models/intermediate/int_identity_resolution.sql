{{
    config(
        materialized='table',
        partition_by={
            "field": "updated_at",
            "data_type": "timestamp",
            "granularity": "day"
        }
    )
}}

WITH crm_records AS (
    SELECT
        customer_id AS snowflake_customer_id,
        NULL AS ga4_client_id,
        TO_HEX(SHA256(LOWER(TRIM(email)))) AS email_hash,
        TO_HEX(SHA256(REGEXP_REPLACE(phone, r'[^0-9]', ''))) AS phone_hash,
        LOWER(TRIM(last_name)) AS normalized_last_name,
        zip_code
    FROM {{ source('rv_staging', 'customer_personas') }}
),

ga4_users AS (
    SELECT DISTINCT
        NULL AS snowflake_customer_id,
        user_id AS ga4_client_id,
        TO_HEX(SHA256(LOWER(TRIM(email)))) AS email_hash,
        TO_HEX(SHA256(REGEXP_REPLACE(phone, r'[^0-9]', ''))) AS phone_hash,
        LOWER(TRIM(last_name)) AS normalized_last_name,
        zip_code
    FROM {{ source('rv_staging', 'identity_map') }}
    WHERE ga4_client_id IS NOT NULL
),

-- Pass 1: exact email hash match
email_matches AS (
    SELECT
        {{ dbt_utils.generate_surrogate_key(['crm.snowflake_customer_id', 'ga4.ga4_client_id']) }} AS master_entity_id,
        crm.snowflake_customer_id,
        ga4.ga4_client_id,
        crm.email_hash,
        crm.phone_hash,
        'email_hash' AS match_method,
        1.0 AS confidence_score
    FROM crm_records crm
    INNER JOIN ga4_users ga4
        ON crm.email_hash = ga4.email_hash
        AND crm.email_hash IS NOT NULL
        AND crm.email_hash != ''
),

-- Pass 2: phone hash match for unmatched records
phone_matches AS (
    SELECT
        {{ dbt_utils.generate_surrogate_key(['crm.snowflake_customer_id', 'ga4.ga4_client_id']) }} AS master_entity_id,
        crm.snowflake_customer_id,
        ga4.ga4_client_id,
        crm.email_hash,
        crm.phone_hash,
        'phone_hash' AS match_method,
        0.9 AS confidence_score
    FROM crm_records crm
    INNER JOIN ga4_users ga4
        ON crm.phone_hash = ga4.phone_hash
        AND crm.phone_hash IS NOT NULL
        AND crm.phone_hash != ''
    WHERE crm.snowflake_customer_id NOT IN (SELECT snowflake_customer_id FROM email_matches)
      AND ga4.ga4_client_id NOT IN (SELECT ga4_client_id FROM email_matches)
),

-- Pass 3: ZIP + last name match for remaining
zip_name_matches AS (
    SELECT
        {{ dbt_utils.generate_surrogate_key(['crm.snowflake_customer_id', 'ga4.ga4_client_id']) }} AS master_entity_id,
        crm.snowflake_customer_id,
        ga4.ga4_client_id,
        crm.email_hash,
        crm.phone_hash,
        'zip_name' AS match_method,
        0.7 AS confidence_score
    FROM crm_records crm
    INNER JOIN ga4_users ga4
        ON crm.zip_code = ga4.zip_code
        AND crm.normalized_last_name = ga4.normalized_last_name
        AND crm.zip_code IS NOT NULL
        AND crm.normalized_last_name IS NOT NULL
    WHERE crm.snowflake_customer_id NOT IN (
            SELECT snowflake_customer_id FROM email_matches
            UNION ALL SELECT snowflake_customer_id FROM phone_matches
          )
      AND ga4.ga4_client_id NOT IN (
            SELECT ga4_client_id FROM email_matches
            UNION ALL SELECT ga4_client_id FROM phone_matches
          )
),

-- Unmatched CRM records get their own master_entity_id
unmatched_crm AS (
    SELECT
        {{ dbt_utils.generate_surrogate_key(['crm.snowflake_customer_id']) }} AS master_entity_id,
        crm.snowflake_customer_id,
        CAST(NULL AS STRING) AS ga4_client_id,
        crm.email_hash,
        crm.phone_hash,
        'single_source' AS match_method,
        0.5 AS confidence_score
    FROM crm_records crm
    WHERE crm.snowflake_customer_id NOT IN (
        SELECT snowflake_customer_id FROM email_matches
        UNION ALL SELECT snowflake_customer_id FROM phone_matches
        UNION ALL SELECT snowflake_customer_id FROM zip_name_matches
    )
),

combined AS (
    SELECT * FROM email_matches
    UNION ALL
    SELECT * FROM phone_matches
    UNION ALL
    SELECT * FROM zip_name_matches
    UNION ALL
    SELECT * FROM unmatched_crm
)

SELECT
    master_entity_id,
    snowflake_customer_id,
    ga4_client_id,
    email_hash,
    phone_hash,
    match_method,
    confidence_score,
    CURRENT_TIMESTAMP() AS created_at,
    CURRENT_TIMESTAMP() AS updated_at
FROM combined
