"""Monitoring: Feature drift detection via Jensen-Shannon divergence."""

from kfp import dsl
from kfp.dsl import component, Output, Metrics


@component(
    base_image="python:3.11-slim",
    packages_to_install=[
        "google-cloud-bigquery>=3.25.0",
        "scipy>=1.14.0",
        "numpy>=1.26.0",
        "pandas>=2.2.0",
        "pyarrow>=15.0.0",
    ],
)
def check_drift(
    project_id: str,
    features_dataset: str,
    monitoring_dataset: str,
    drift_threshold: float,
    metrics: Output[Metrics],
) -> list:
    """Compare recent prediction features against training baseline."""
    import numpy as np
    import pandas as pd
    from google.cloud import bigquery
    from scipy.spatial.distance import jensenshannon

    client = bigquery.Client(project=project_id)

    numeric_features = [
        "days_since_last_purchase", "purchase_count_3yr", "total_ltv_usd",
        "avg_order_value", "sessions_30d", "sessions_90d",
        "vin_pages_viewed_30d", "financing_page_views_30d",
        "avg_time_on_site_seconds", "bounce_rate_30d",
        "household_income_est", "email_click_rate_90d",
    ]

    # Training baseline distribution
    baseline_query = f"""
        SELECT {', '.join(numeric_features)}
        FROM `{features_dataset}.v_training_dataset`
        WHERE split = 'train'
    """
    baseline_df = client.query(baseline_query).to_dataframe()

    # Recent serving distribution (last 7 days of predictions)
    recent_query = f"""
        SELECT f.{', f.'.join(numeric_features)}
        FROM `{monitoring_dataset}.prediction_logs` p
        JOIN `{features_dataset}.v_customer_features_latest` f
            ON p.customer_id = f.master_entity_id
        WHERE p.scored_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
    """
    recent_df = client.query(recent_query).to_dataframe()

    if len(recent_df) < 100:
        metrics.log_metric("skipped", 1)
        return []

    drifted_features = []
    for col in numeric_features:
        baseline_vals = baseline_df[col].dropna()
        recent_vals = recent_df[col].dropna()

        # Bin into 50 buckets for JSD computation
        combined = pd.concat([baseline_vals, recent_vals])
        bins = np.histogram_bin_edges(combined, bins=50)

        baseline_hist, _ = np.histogram(baseline_vals, bins=bins, density=True)
        recent_hist, _ = np.histogram(recent_vals, bins=bins, density=True)

        baseline_hist = baseline_hist + 1e-10
        recent_hist = recent_hist + 1e-10

        jsd = float(jensenshannon(baseline_hist, recent_hist))
        metrics.log_metric(f"jsd_{col}", jsd)

        if jsd > drift_threshold:
            drifted_features.append({"feature": col, "jsd": jsd})

    metrics.log_metric("drifted_feature_count", len(drifted_features))
    return drifted_features


@dsl.pipeline(
    name="rv-drift-monitoring",
    description="Daily feature drift check against training baseline",
)
def drift_pipeline(
    project_id: str,
    features_dataset: str = "rv_features",
    monitoring_dataset: str = "rv_ml_monitoring",
    drift_threshold: float = 0.1,
):
    check_drift(
        project_id=project_id,
        features_dataset=features_dataset,
        monitoring_dataset=monitoring_dataset,
        drift_threshold=drift_threshold,
    )


if __name__ == "__main__":
    from kfp import compiler
    compiler.Compiler().compile(drift_pipeline, "drift_pipeline.yaml")
