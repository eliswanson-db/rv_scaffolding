"""Cloud Composer DAG: Incremental Snowflake -> BigQuery sync."""

from datetime import datetime, timedelta

from airflow import DAG
from airflow.models import Variable
from airflow.operators.python import PythonOperator
from airflow.providers.google.cloud.operators.bigquery import (
    BigQueryExecuteQueryOperator,
    BigQueryInsertJobOperator,
)
from airflow.providers.snowflake.operators.snowflake import SnowflakeOperator
from airflow.providers.google.cloud.transfers.gcs_to_bigquery import (
    GCSToBigQueryOperator,
)

GCS_BUCKET = Variable.get("gcs_bucket", default_var="rv-lead-scoring-staging")
BQ_PROJECT = Variable.get("bq_project")
SNOWFLAKE_CONN_ID = Variable.get("snowflake_conn_id", default_var="snowflake_default")

SOURCE_TABLES = [
    {
        "name": "transactions",
        "snowflake_table": "RAW.PUBLIC.TRANSACTIONS",
        "bq_table": f"{BQ_PROJECT}.rv_staging.transactions",
        "timestamp_col": "updated_at",
    },
    {
        "name": "customer_personas",
        "snowflake_table": "RAW.PUBLIC.CUSTOMER_PERSONAS",
        "bq_table": f"{BQ_PROJECT}.rv_staging.customer_personas",
        "timestamp_col": "updated_at",
    },
]

default_args = {
    "owner": "data-engineering",
    "retries": 3,
    "retry_delay": timedelta(minutes=5),
    "email_on_failure": True,
}


def get_watermark(source_name: str, **context):
    from google.cloud import bigquery

    client = bigquery.Client(project=BQ_PROJECT)
    query = f"""
        SELECT COALESCE(MAX(watermark_ts), TIMESTAMP('1970-01-01'))
        FROM `{BQ_PROJECT}.rv_ml_monitoring.sync_watermarks`
        WHERE source_table = '{source_name}'
    """
    result = list(client.query(query).result())
    watermark = result[0][0].isoformat()
    context["ti"].xcom_push(key=f"{source_name}_watermark", value=watermark)
    return watermark


def update_watermark(source_name: str, **context):
    from google.cloud import bigquery

    client = bigquery.Client(project=BQ_PROJECT)
    rows = [
        {
            "source_table": source_name,
            "watermark_ts": datetime.utcnow().isoformat(),
            "synced_at": datetime.utcnow().isoformat(),
        }
    ]
    table_ref = f"{BQ_PROJECT}.rv_ml_monitoring.sync_watermarks"
    client.insert_rows_json(table_ref, rows)


with DAG(
    dag_id="rv_snowflake_incremental_sync",
    default_args=default_args,
    description="Nightly incremental sync from Snowflake to BigQuery",
    schedule_interval="0 2 * * *",
    start_date=datetime(2026, 1, 1),
    catchup=False,
    tags=["rv-lead-scoring", "ingestion"],
) as dag:

    for source in SOURCE_TABLES:
        name = source["name"]

        watermark_task = PythonOperator(
            task_id=f"get_watermark_{name}",
            python_callable=get_watermark,
            op_kwargs={"source_name": name},
        )

        export_task = SnowflakeOperator(
            task_id=f"export_{name}",
            snowflake_conn_id=SNOWFLAKE_CONN_ID,
            sql=f"""
                COPY INTO @rv_gcs_stage/{name}/
                FROM (
                    SELECT * FROM {source['snowflake_table']}
                    WHERE {source['timestamp_col']} > '{{{{ ti.xcom_pull(key='{name}_watermark') }}}}'
                )
                FILE_FORMAT = (TYPE = PARQUET)
                HEADER = TRUE
                OVERWRITE = TRUE;
            """,
        )

        load_task = GCSToBigQueryOperator(
            task_id=f"load_{name}_to_bq",
            bucket=GCS_BUCKET,
            source_objects=[f"{name}/*.parquet"],
            destination_project_dataset_table=source["bq_table"],
            source_format="PARQUET",
            write_disposition="WRITE_APPEND",
            autodetect=False,
        )

        update_task = PythonOperator(
            task_id=f"update_watermark_{name}",
            python_callable=update_watermark,
            op_kwargs={"source_name": name},
        )

        watermark_task >> export_task >> load_task >> update_task

    run_dbt = BigQueryExecuteQueryOperator(
        task_id="run_dbt_models",
        sql="SELECT 1",  # Placeholder: in practice, trigger dbt via BashOperator or KubernetesPodOperator
        use_legacy_sql=False,
    )

    for source in SOURCE_TABLES:
        dag.get_task(f"update_watermark_{source['name']}") >> run_dbt
