WITH source AS (
    SELECT * FROM {{ source('rv_staging', 'transactions') }}
),

deduplicated AS (
    SELECT
        *,
        ROW_NUMBER() OVER (PARTITION BY transaction_id ORDER BY loaded_at DESC) AS _rn
    FROM source
),

cleaned AS (
    SELECT
        transaction_id,
        customer_id,
        CAST(purchase_date AS DATE) AS purchase_date,
        CASE
            WHEN LOWER(product_category) IN ('class a', 'class_a') THEN 'Class A'
            WHEN LOWER(product_category) IN ('class b', 'class_b') THEN 'Class B'
            WHEN LOWER(product_category) IN ('class c', 'class_c') THEN 'Class C'
            WHEN LOWER(product_category) IN ('travel trailer', 'travel_trailer', 'tt') THEN 'Travel Trailer'
            WHEN LOWER(product_category) IN ('fifth wheel', 'fifth_wheel', '5th wheel') THEN 'Fifth Wheel'
            WHEN LOWER(product_category) IN ('accessories', 'parts') THEN 'Parts & Accessories'
            WHEN LOWER(product_category) IN ('service', 'maintenance') THEN 'Service'
            ELSE COALESCE(product_category, 'Unknown')
        END AS product_category,
        CAST(amount AS FLOAT64) AS amount,
        COALESCE(channel, 'Unknown') AS channel,
        loaded_at
    FROM deduplicated
    WHERE _rn = 1
)

SELECT * FROM cleaned
