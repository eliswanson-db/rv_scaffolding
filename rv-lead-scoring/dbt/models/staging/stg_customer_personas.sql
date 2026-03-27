WITH source AS (
    SELECT * FROM {{ source('rv_staging', 'customer_personas') }}
),

cleaned AS (
    SELECT
        customer_id,
        CASE
            WHEN LOWER(persona_segment) LIKE '%adventure%family%' THEN 'Adventure Family'
            WHEN LOWER(persona_segment) LIKE '%retiree%' THEN 'Active Retiree'
            WHEN LOWER(persona_segment) LIKE '%digital%nomad%' THEN 'Digital Nomad'
            WHEN LOWER(persona_segment) LIKE '%adventurer%'
              OR LOWER(persona_segment) LIKE '%boondock%' THEN 'Adventurer/Boondocker'
            ELSE 'Unknown'
        END AS persona_segment,
        COALESCE(age_bracket, 'Unknown') AS age_bracket,
        CAST(household_income_est AS FLOAT64) AS household_income_est,
        CAST(family_size AS INT64) AS family_size,
        zip_code,
        COALESCE(homeowner, FALSE) AS homeowner,
        loaded_at
    FROM source
)

SELECT * FROM cleaned
