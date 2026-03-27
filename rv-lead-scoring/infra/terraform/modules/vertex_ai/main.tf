# --- Service Account for Vertex AI Pipelines ---

resource "google_service_account" "vertex_pipelines" {
  account_id   = "rv-vertex-pipelines-${var.environment}"
  display_name = "RV Lead Scoring - Vertex AI Pipelines (${var.environment})"
  project      = var.project_id
}

resource "google_project_iam_member" "vertex_pipelines_ai" {
  project = var.project_id
  role    = "roles/aiplatform.user"
  member  = "serviceAccount:${google_service_account.vertex_pipelines.email}"
}

resource "google_project_iam_member" "vertex_pipelines_bq" {
  project = var.project_id
  role    = "roles/bigquery.dataEditor"
  member  = "serviceAccount:${google_service_account.vertex_pipelines.email}"
}

resource "google_project_iam_member" "vertex_pipelines_gcs" {
  project = var.project_id
  role    = "roles/storage.objectAdmin"
  member  = "serviceAccount:${google_service_account.vertex_pipelines.email}"
}

# --- Feature Store (BQ-backed) ---

resource "google_vertex_ai_feature_online_store" "rv_features" {
  name     = "rv-lead-scoring-features-${var.environment}"
  project  = var.project_id
  region   = var.region

  bigtable {
    auto_scaling {
      min_node_count = 1
      max_node_count = var.environment == "prod" ? 5 : 1
      cpu_utilization_target = 70
    }
  }
}

resource "google_vertex_ai_feature_online_store_featureview" "customer_features" {
  name                 = "customer_features"
  region               = var.region
  feature_online_store = google_vertex_ai_feature_online_store.rv_features.name
  project              = var.project_id

  big_query_source {
    uri                = "bq://${var.project_id}.${var.bq_features_dataset}.customer_features_snapshot"
    entity_id_columns  = ["master_entity_id"]
  }

  sync_config {
    cron = "0 4 * * *"
  }
}

# --- Model Serving Endpoint ---

resource "google_vertex_ai_endpoint" "rv_scoring" {
  name         = "rv-lead-scoring-${var.environment}"
  display_name = "RV Lead Scoring Endpoint (${var.environment})"
  location     = var.region
  project      = var.project_id
}

# --- Outputs ---

output "feature_store_id" {
  value = google_vertex_ai_feature_online_store.rv_features.name
}

output "feature_view_id" {
  value = google_vertex_ai_feature_online_store_featureview.customer_features.name
}

output "endpoint_id" {
  value = google_vertex_ai_endpoint.rv_scoring.name
}

output "pipelines_sa_email" {
  value = google_service_account.vertex_pipelines.email
}
