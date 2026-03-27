-- Point-in-time correct training dataset
-- Features at snapshot date T, label looks forward T to T+90d
-- Feature window: 18 months prior to T

CREATE OR REPLACE VIEW `rv_features.v_training_dataset` AS

WITH snapshot_dates AS (
    -- Generate monthly snapshot dates for the last 18 months
    SELECT snapshot_date
    FROM UNNEST(GENERATE_DATE_ARRAY(
        DATE_SUB(CURRENT_DATE(), INTERVAL 18 MONTH),
        DATE_SUB(CURRENT_DATE(), INTERVAL 90 DAY),  -- need 90d forward for labels
        INTERVAL 1 MONTH
    )) AS snapshot_date
),

features_at_t AS (
    SELECT
        f.master_entity_id,
        f.snapshot_date,
        f.days_since_last_purchase,
        f.purchase_count_3yr,
        f.total_ltv_usd,
        f.avg_order_value,
        f.days_since_last_service,
        f.sessions_30d,
        f.sessions_60d,
        f.sessions_90d,
        f.vin_pages_viewed_30d,
        f.financing_page_views_30d,
        f.avg_time_on_site_seconds,
        f.bounce_rate_30d,
        f.age_bracket,
        f.household_income_est,
        f.zip_wealth_index,
        f.persona_segment,
        f.email_click_rate_90d,
        f.lead_form_submissions,
        f.trade_in_inquiries
    FROM `rv_features.customer_features_snapshot` f
    INNER JOIN snapshot_dates sd ON f.snapshot_date = sd.snapshot_date
),

labels AS (
    SELECT
        i.master_entity_id,
        sd.snapshot_date,
        MAX(CASE
            WHEN t.purchase_date BETWEEN sd.snapshot_date AND DATE_ADD(sd.snapshot_date, INTERVAL 90 DAY)
                 AND t.product_category NOT IN ('Parts & Accessories', 'Service')
            THEN 1 ELSE 0
        END) AS purchased_90d
    FROM `rv_staging.identity_map` i
    CROSS JOIN snapshot_dates sd
    LEFT JOIN `rv_staging.transactions` t
        ON i.snowflake_customer_id = t.customer_id
    GROUP BY 1, 2
),

joined AS (
    SELECT
        f.*,
        l.purchased_90d,
        -- Deterministic train/val/test split by entity hash
        MOD(ABS(FARM_FINGERPRINT(f.master_entity_id)), 100) AS split_bucket
    FROM features_at_t f
    INNER JOIN labels l
        ON f.master_entity_id = l.master_entity_id
        AND f.snapshot_date = l.snapshot_date
    -- Exclude customers with < 30 days of history
    WHERE f.days_since_last_purchase < 9999
       OR f.sessions_90d > 0
)

SELECT
    *,
    CASE
        WHEN split_bucket < 70 THEN 'train'
        WHEN split_bucket < 85 THEN 'validation'
        ELSE 'test'
    END AS split
FROM joined
