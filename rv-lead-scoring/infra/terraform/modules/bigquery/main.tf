resource "google_bigquery_dataset" "rv_staging" {
  dataset_id    = "rv_staging"
  project       = var.project_id
  location      = var.region
  friendly_name = "RV Staging"
  description   = "Staging dataset for Snowflake-sourced transaction, persona, and identity data"
  labels        = merge(var.dataset_labels, { layer = "staging" })

  default_table_expiration_ms = null
}

resource "google_bigquery_dataset" "rv_features" {
  dataset_id    = "rv_features"
  project       = var.project_id
  location      = var.region
  friendly_name = "RV Features"
  description   = "Computed features, feature snapshots, and models"
  labels        = merge(var.dataset_labels, { layer = "features" })
}

resource "google_bigquery_dataset" "rv_ml_monitoring" {
  dataset_id    = "rv_ml_monitoring"
  project       = var.project_id
  location      = var.region
  friendly_name = "RV ML Monitoring"
  description   = "Prediction logs, drift scores, and model performance metrics"
  labels        = merge(var.dataset_labels, { layer = "monitoring" })
}

# --- Staging tables ---

resource "google_bigquery_table" "transactions" {
  dataset_id = google_bigquery_dataset.rv_staging.dataset_id
  table_id   = "transactions"
  project    = var.project_id

  schema = jsonencode([
    { name = "transaction_id",    type = "STRING",  mode = "REQUIRED" },
    { name = "customer_id",       type = "STRING",  mode = "REQUIRED" },
    { name = "purchase_date",     type = "DATE",    mode = "REQUIRED" },
    { name = "product_category",  type = "STRING",  mode = "NULLABLE" },
    { name = "amount",            type = "FLOAT64", mode = "REQUIRED" },
    { name = "channel",           type = "STRING",  mode = "NULLABLE" },
    { name = "loaded_at",         type = "TIMESTAMP", mode = "NULLABLE" },
  ])
}

resource "google_bigquery_table" "customer_personas" {
  dataset_id = google_bigquery_dataset.rv_staging.dataset_id
  table_id   = "customer_personas"
  project    = var.project_id

  schema = jsonencode([
    { name = "customer_id",          type = "STRING",  mode = "REQUIRED" },
    { name = "persona_segment",      type = "STRING",  mode = "NULLABLE" },
    { name = "age_bracket",          type = "STRING",  mode = "NULLABLE" },
    { name = "household_income_est", type = "FLOAT64", mode = "NULLABLE" },
    { name = "family_size",          type = "INT64",   mode = "NULLABLE" },
    { name = "zip_code",             type = "STRING",  mode = "NULLABLE" },
    { name = "homeowner",            type = "BOOL",    mode = "NULLABLE" },
    { name = "loaded_at",            type = "TIMESTAMP", mode = "NULLABLE" },
  ])
}

resource "google_bigquery_table" "identity_map" {
  dataset_id = google_bigquery_dataset.rv_staging.dataset_id
  table_id   = "identity_map"
  project    = var.project_id

  schema = jsonencode([
    { name = "master_entity_id",      type = "STRING",    mode = "REQUIRED" },
    { name = "snowflake_customer_id", type = "STRING",    mode = "NULLABLE" },
    { name = "ga4_client_id",         type = "STRING",    mode = "NULLABLE" },
    { name = "email_hash",            type = "STRING",    mode = "NULLABLE" },
    { name = "phone_hash",            type = "STRING",    mode = "NULLABLE" },
    { name = "match_method",          type = "STRING",    mode = "NULLABLE" },
    { name = "confidence_score",      type = "FLOAT64",   mode = "NULLABLE" },
    { name = "created_at",            type = "TIMESTAMP", mode = "REQUIRED" },
    { name = "updated_at",            type = "TIMESTAMP", mode = "REQUIRED" },
  ])
}

# --- Monitoring tables ---

resource "google_bigquery_table" "prediction_logs" {
  dataset_id = google_bigquery_dataset.rv_ml_monitoring.dataset_id
  table_id   = "prediction_logs"
  project    = var.project_id

  time_partitioning {
    type  = "DAY"
    field = "scored_at"
  }

  schema = jsonencode([
    { name = "prediction_id",      type = "STRING",    mode = "REQUIRED" },
    { name = "customer_id",        type = "STRING",    mode = "REQUIRED" },
    { name = "propensity_score",   type = "FLOAT64",   mode = "REQUIRED" },
    { name = "score_band",         type = "STRING",    mode = "REQUIRED" },
    { name = "model_version",      type = "STRING",    mode = "REQUIRED" },
    { name = "top_features",       type = "JSON",      mode = "NULLABLE" },
    { name = "scored_at",          type = "TIMESTAMP", mode = "REQUIRED" },
    { name = "request_latency_ms", type = "INT64",     mode = "NULLABLE" },
  ])
}

resource "google_bigquery_table" "sync_watermarks" {
  dataset_id = google_bigquery_dataset.rv_ml_monitoring.dataset_id
  table_id   = "sync_watermarks"
  project    = var.project_id

  schema = jsonencode([
    { name = "source_table", type = "STRING",    mode = "REQUIRED" },
    { name = "watermark_ts", type = "TIMESTAMP", mode = "REQUIRED" },
    { name = "synced_at",    type = "TIMESTAMP", mode = "REQUIRED" },
    { name = "rows_synced",  type = "INT64",     mode = "NULLABLE" },
  ])
}

# --- IAM ---

resource "google_bigquery_dataset_iam_member" "feature_pipeline_staging" {
  dataset_id = google_bigquery_dataset.rv_staging.dataset_id
  project    = var.project_id
  role       = "roles/bigquery.dataEditor"
  member     = "serviceAccount:${var.feature_pipeline_sa_email}"
}

resource "google_bigquery_dataset_iam_member" "feature_pipeline_features" {
  dataset_id = google_bigquery_dataset.rv_features.dataset_id
  project    = var.project_id
  role       = "roles/bigquery.dataEditor"
  member     = "serviceAccount:${var.feature_pipeline_sa_email}"
}

resource "google_bigquery_dataset_iam_member" "serving_monitoring" {
  dataset_id = google_bigquery_dataset.rv_ml_monitoring.dataset_id
  project    = var.project_id
  role       = "roles/bigquery.dataEditor"
  member     = "serviceAccount:${var.serving_sa_email}"
}

resource "google_bigquery_dataset_iam_member" "serving_features_read" {
  dataset_id = google_bigquery_dataset.rv_features.dataset_id
  project    = var.project_id
  role       = "roles/bigquery.dataViewer"
  member     = "serviceAccount:${var.serving_sa_email}"
}

# --- Outputs ---

output "staging_dataset_id" {
  value = google_bigquery_dataset.rv_staging.dataset_id
}

output "features_dataset_id" {
  value = google_bigquery_dataset.rv_features.dataset_id
}

output "monitoring_dataset_id" {
  value = google_bigquery_dataset.rv_ml_monitoring.dataset_id
}
