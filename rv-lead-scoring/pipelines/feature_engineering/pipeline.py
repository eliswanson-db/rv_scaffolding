"""KFP pipeline: Feature computation -> validation -> Feature Store ingest."""

from kfp import dsl
from kfp.dsl import component, Output, Artifact, Metrics
from google.cloud import aiplatform


@component(
    base_image="python:3.11-slim",
    packages_to_install=["google-cloud-bigquery>=3.25.0"],
)
def compute_features(
    project_id: str,
    features_dataset: str,
    snapshot_date: str,
) -> str:
    """Execute feature view SQL and write to snapshot table."""
    from google.cloud import bigquery

    client = bigquery.Client(project=project_id)
    dest_table = f"{project_id}.{features_dataset}.customer_features_snapshot${snapshot_date.replace('-', '')}"

    query = f"""
        SELECT *, DATE '{snapshot_date}' AS snapshot_date
        FROM `{features_dataset}.v_customer_features_latest`
    """

    job_config = bigquery.QueryJobConfig(
        destination=dest_table,
        write_disposition="WRITE_TRUNCATE",
        time_partitioning=bigquery.TimePartitioning(
            type_=bigquery.TimePartitioningType.DAY,
            field="snapshot_date",
        ),
    )

    job = client.query(query, job_config=job_config)
    job.result()
    return dest_table


@component(
    base_image="python:3.11-slim",
    packages_to_install=["google-cloud-bigquery>=3.25.0"],
)
def validate_features(
    project_id: str,
    snapshot_table: str,
    max_null_rate: float,
    metrics: Output[Metrics],
):
    """Validate feature null rates and row counts."""
    from google.cloud import bigquery

    client = bigquery.Client(project=project_id)

    count_result = list(client.query(f"SELECT COUNT(*) FROM `{snapshot_table}`").result())
    row_count = count_result[0][0]
    metrics.log_metric("row_count", row_count)
    assert row_count > 0, "Feature snapshot is empty"

    feature_cols = [
        "days_since_last_purchase", "purchase_count_3yr", "total_ltv_usd",
        "avg_order_value", "days_since_last_service", "sessions_30d",
        "sessions_60d", "sessions_90d", "vin_pages_viewed_30d",
        "financing_page_views_30d", "avg_time_on_site_seconds",
        "bounce_rate_30d", "age_bracket", "household_income_est",
        "zip_wealth_index", "persona_segment", "email_click_rate_90d",
        "lead_form_submissions", "trade_in_inquiries",
    ]

    for col in feature_cols:
        null_query = f"""
            SELECT SAFE_DIVIDE(COUNTIF({col} IS NULL), COUNT(*))
            FROM `{snapshot_table}`
        """
        null_rate = list(client.query(null_query).result())[0][0] or 0.0
        metrics.log_metric(f"null_rate_{col}", null_rate)
        assert null_rate <= max_null_rate, f"{col} null rate {null_rate:.2%} exceeds {max_null_rate:.2%}"


@component(
    base_image="python:3.11-slim",
    packages_to_install=["google-cloud-aiplatform>=1.70.0"],
)
def sync_feature_store(
    project_id: str,
    region: str,
    feature_store_id: str,
    feature_view_id: str,
):
    """Trigger Feature Store sync from BQ snapshot."""
    from google.cloud import aiplatform

    aiplatform.init(project=project_id, location=region)

    feature_view = aiplatform.FeatureView(
        feature_view_name=feature_view_id,
        feature_online_store_id=feature_store_id,
    )
    sync_response = feature_view.sync()
    return sync_response.resource_name


@dsl.pipeline(
    name="rv-feature-engineering",
    description="Compute features, validate, and sync to Feature Store",
)
def feature_pipeline(
    project_id: str,
    region: str = "us-central1",
    features_dataset: str = "rv_features",
    snapshot_date: str = "2026-03-26",
    feature_store_id: str = "rv-lead-scoring-features-dev",
    feature_view_id: str = "customer_features",
    max_null_rate: float = 0.20,
):
    compute_task = compute_features(
        project_id=project_id,
        features_dataset=features_dataset,
        snapshot_date=snapshot_date,
    )

    validate_task = validate_features(
        project_id=project_id,
        snapshot_table=compute_task.output,
        max_null_rate=max_null_rate,
    )

    sync_task = sync_feature_store(
        project_id=project_id,
        region=region,
        feature_store_id=feature_store_id,
        feature_view_id=feature_view_id,
    )
    sync_task.after(validate_task)


if __name__ == "__main__":
    from kfp import compiler
    compiler.Compiler().compile(feature_pipeline, "feature_pipeline.yaml")
