-- Master feature view: 19 features across 5 signal families
-- Joined on master_entity_id from identity resolution

CREATE OR REPLACE VIEW `rv_features.v_customer_features_latest` AS

WITH identity AS (
    SELECT master_entity_id, snowflake_customer_id, ga4_client_id
    FROM `rv_staging.identity_map`
),

-- RFM features from transaction history
rfm AS (
    SELECT
        i.master_entity_id,
        DATE_DIFF(CURRENT_DATE(), MAX(t.purchase_date), DAY) AS days_since_last_purchase,
        COUNT(CASE WHEN t.purchase_date >= DATE_SUB(CURRENT_DATE(), INTERVAL 3 YEAR)
                        AND t.product_category NOT IN ('Parts & Accessories', 'Service')
                   THEN 1 END) AS purchase_count_3yr,
        SUM(t.amount) AS total_ltv_usd,
        AVG(t.amount) AS avg_order_value,
        DATE_DIFF(CURRENT_DATE(),
            MAX(CASE WHEN t.product_category = 'Service' THEN t.purchase_date END),
            DAY) AS days_since_last_service
    FROM identity i
    LEFT JOIN `rv_staging.transactions` t
        ON i.snowflake_customer_id = t.customer_id
    GROUP BY 1
),

-- Behavioral features from GA4
behavioral AS (
    SELECT
        i.master_entity_id,
        COUNTIF(event_date >= DATE_SUB(CURRENT_DATE(), INTERVAL 30 DAY)) AS sessions_30d,
        COUNTIF(event_date >= DATE_SUB(CURRENT_DATE(), INTERVAL 60 DAY)) AS sessions_60d,
        COUNT(*) AS sessions_90d,
        COUNTIF(page_location LIKE '%/inventory/%'
            AND event_date >= DATE_SUB(CURRENT_DATE(), INTERVAL 30 DAY)) AS vin_pages_viewed_30d,
        COUNTIF((page_location LIKE '%financing%' OR page_location LIKE '%pricing%')
            AND event_date >= DATE_SUB(CURRENT_DATE(), INTERVAL 30 DAY)) AS financing_page_views_30d,
        AVG(engagement_time_msec / 1000.0) AS avg_time_on_site_seconds,
        SAFE_DIVIDE(
            COUNTIF(engagement_time_msec < 10000),
            COUNT(*)
        ) AS bounce_rate_30d
    FROM identity i
    LEFT JOIN `rv_features.ga4_sessions_flat` s
        ON i.ga4_client_id = s.user_pseudo_id
    WHERE s.event_date >= DATE_SUB(CURRENT_DATE(), INTERVAL 90 DAY)
    GROUP BY 1
),

-- Persona / demographic features
persona AS (
    SELECT
        i.master_entity_id,
        p.age_bracket,
        p.household_income_est,
        CAST(NULL AS FLOAT64) AS zip_wealth_index,  -- to be enriched from ZIP lookup table
        p.persona_segment
    FROM identity i
    LEFT JOIN `rv_staging.customer_personas` p
        ON i.snowflake_customer_id = p.customer_id
),

-- Engagement features (placeholder sources)
engagement AS (
    SELECT
        i.master_entity_id,
        CAST(NULL AS FLOAT64) AS email_click_rate_90d,  -- from email platform integration
        0 AS lead_form_submissions,  -- from CRM lead forms
        0 AS trade_in_inquiries      -- from CRM trade-in records
    FROM identity i
)

SELECT
    i.master_entity_id,

    -- RFM (5)
    COALESCE(r.days_since_last_purchase, 9999) AS days_since_last_purchase,
    COALESCE(r.purchase_count_3yr, 0) AS purchase_count_3yr,
    COALESCE(r.total_ltv_usd, 0.0) AS total_ltv_usd,
    COALESCE(r.avg_order_value, 0.0) AS avg_order_value,
    COALESCE(r.days_since_last_service, 9999) AS days_since_last_service,

    -- Behavioral (7)
    COALESCE(b.sessions_30d, 0) AS sessions_30d,
    COALESCE(b.sessions_60d, 0) AS sessions_60d,
    COALESCE(b.sessions_90d, 0) AS sessions_90d,
    COALESCE(b.vin_pages_viewed_30d, 0) AS vin_pages_viewed_30d,
    COALESCE(b.financing_page_views_30d, 0) AS financing_page_views_30d,
    COALESCE(b.avg_time_on_site_seconds, 0.0) AS avg_time_on_site_seconds,
    COALESCE(b.bounce_rate_30d, 1.0) AS bounce_rate_30d,

    -- Persona (4)
    COALESCE(p.age_bracket, 'Unknown') AS age_bracket,
    COALESCE(p.household_income_est, 0.0) AS household_income_est,
    COALESCE(p.zip_wealth_index, 0.0) AS zip_wealth_index,
    COALESCE(p.persona_segment, 'Unknown') AS persona_segment,

    -- Engagement (3)
    COALESCE(e.email_click_rate_90d, 0.0) AS email_click_rate_90d,
    COALESCE(e.lead_form_submissions, 0) AS lead_form_submissions,
    COALESCE(e.trade_in_inquiries, 0) AS trade_in_inquiries,

    CURRENT_TIMESTAMP() AS snapshot_ts

FROM identity i
LEFT JOIN rfm r USING (master_entity_id)
LEFT JOIN behavioral b USING (master_entity_id)
LEFT JOIN persona p USING (master_entity_id)
LEFT JOIN engagement e USING (master_entity_id)
