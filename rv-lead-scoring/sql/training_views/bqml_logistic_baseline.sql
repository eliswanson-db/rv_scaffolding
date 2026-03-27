-- BQML logistic regression baseline model

-- Train
CREATE OR REPLACE MODEL `rv_features.logistic_baseline`
OPTIONS(
    model_type = 'LOGISTIC_REG',
    auto_class_weights = TRUE,
    input_label_cols = ['purchased_90d'],
    data_split_method = 'CUSTOM',
    data_split_col = 'split_flag',
    max_iterations = 50
) AS

SELECT
    days_since_last_purchase,
    purchase_count_3yr,
    total_ltv_usd,
    avg_order_value,
    days_since_last_service,
    sessions_30d,
    sessions_60d,
    sessions_90d,
    vin_pages_viewed_30d,
    financing_page_views_30d,
    avg_time_on_site_seconds,
    bounce_rate_30d,
    age_bracket,
    household_income_est,
    zip_wealth_index,
    persona_segment,
    email_click_rate_90d,
    lead_form_submissions,
    trade_in_inquiries,
    purchased_90d,
    CASE WHEN split = 'train' THEN FALSE ELSE TRUE END AS split_flag
FROM `rv_features.v_training_dataset`
WHERE split IN ('train', 'validation');


-- Evaluate on test set
SELECT *
FROM ML.EVALUATE(
    MODEL `rv_features.logistic_baseline`,
    (SELECT * FROM `rv_features.v_training_dataset` WHERE split = 'test')
);


-- Feature importance
SELECT *
FROM ML.FEATURE_IMPORTANCE(MODEL `rv_features.logistic_baseline`)
ORDER BY importance_weight DESC;
