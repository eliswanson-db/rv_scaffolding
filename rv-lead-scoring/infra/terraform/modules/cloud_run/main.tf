# --- Service Account ---

resource "google_service_account" "serving" {
  account_id   = "rv-serving-${var.environment}"
  display_name = "RV Lead Scoring - Serving (${var.environment})"
  project      = var.project_id
}

resource "google_project_iam_member" "serving_ai" {
  project = var.project_id
  role    = "roles/aiplatform.user"
  member  = "serviceAccount:${google_service_account.serving.email}"
}

resource "google_project_iam_member" "serving_bq" {
  project = var.project_id
  role    = "roles/bigquery.dataEditor"
  member  = "serviceAccount:${google_service_account.serving.email}"
}

resource "google_project_iam_member" "serving_secrets" {
  project = var.project_id
  role    = "roles/secretmanager.secretAccessor"
  member  = "serviceAccount:${google_service_account.serving.email}"
}

# --- Cloud Run Service ---

resource "google_cloud_run_v2_service" "scoring_api" {
  name     = "rv-lead-scoring-api-${var.environment}"
  location = var.region
  project  = var.project_id

  template {
    service_account = google_service_account.serving.email

    scaling {
      min_instance_count = var.min_instances
      max_instance_count = var.max_instances
    }

    containers {
      image = var.image

      ports {
        container_port = 8080
      }

      resources {
        limits = {
          cpu    = "1"
          memory = "512Mi"
        }
      }

      env {
        name  = "GCP_PROJECT_ID"
        value = var.project_id
      }
      env {
        name  = "GCP_REGION"
        value = var.region
      }
      env {
        name  = "VERTEX_ENDPOINT_ID"
        value = var.vertex_endpoint_id
      }
      env {
        name  = "FEATURE_STORE_ID"
        value = var.feature_store_id
      }
      env {
        name  = "ENVIRONMENT"
        value = var.environment
      }

      startup_probe {
        http_get {
          path = "/health"
        }
        initial_delay_seconds = 5
        period_seconds        = 10
        failure_threshold     = 3
      }

      liveness_probe {
        http_get {
          path = "/health"
        }
        period_seconds = 30
      }
    }
  }
}

# --- Outputs ---

output "service_url" {
  value = google_cloud_run_v2_service.scoring_api.uri
}

output "service_name" {
  value = google_cloud_run_v2_service.scoring_api.name
}

output "serving_sa_email" {
  value = google_service_account.serving.email
}
