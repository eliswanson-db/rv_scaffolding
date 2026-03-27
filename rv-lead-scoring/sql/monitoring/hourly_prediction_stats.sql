-- Hourly prediction volume and latency stats for monitoring dashboard

SELECT
    TIMESTAMP_TRUNC(scored_at, HOUR) AS hour,
    COUNT(*) AS prediction_count,
    COUNTIF(score_band = 'HIGH') AS high_count,
    COUNTIF(score_band = 'MEDIUM') AS medium_count,
    COUNTIF(score_band = 'LOW') AS low_count,
    AVG(propensity_score) AS avg_score,
    AVG(request_latency_ms) AS avg_latency_ms,
    APPROX_QUANTILES(request_latency_ms, 100)[OFFSET(50)] AS p50_latency_ms,
    APPROX_QUANTILES(request_latency_ms, 100)[OFFSET(95)] AS p95_latency_ms,
    APPROX_QUANTILES(request_latency_ms, 100)[OFFSET(99)] AS p99_latency_ms,
    COUNT(DISTINCT model_version) AS model_versions_active
FROM `rv_ml_monitoring.prediction_logs`
WHERE scored_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
GROUP BY 1
ORDER BY 1 DESC
