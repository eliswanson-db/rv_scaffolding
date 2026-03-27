-- Daily score band distribution for trend monitoring

SELECT
    DATE(scored_at) AS date,
    model_version,
    score_band,
    COUNT(*) AS count,
    AVG(propensity_score) AS avg_score,
    STDDEV(propensity_score) AS stddev_score,
    MIN(propensity_score) AS min_score,
    MAX(propensity_score) AS max_score
FROM `rv_ml_monitoring.prediction_logs`
WHERE scored_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 30 DAY)
GROUP BY 1, 2, 3
ORDER BY 1 DESC, 2, 3
