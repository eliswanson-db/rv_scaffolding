resource "google_api_gateway_api" "rv_scoring" {
  provider = google-beta
  api_id   = "rv-lead-scoring-${var.environment}"
  project  = var.project_id
}

resource "google_api_gateway_api_config" "rv_scoring" {
  provider      = google-beta
  api           = google_api_gateway_api.rv_scoring.api_id
  api_config_id = "rv-scoring-config-${var.environment}"
  project       = var.project_id

  openapi_documents {
    document {
      path     = "openapi.yaml"
      contents = base64encode(templatefile("${path.module}/openapi.yaml", {
        cloud_run_url = var.cloud_run_service_url
        project_id    = var.project_id
      }))
    }
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "google_api_gateway_gateway" "rv_scoring" {
  provider   = google-beta
  gateway_id = "rv-lead-scoring-gw-${var.environment}"
  api_config = google_api_gateway_api_config.rv_scoring.id
  region     = var.region
  project    = var.project_id
}

# --- Outputs ---

output "gateway_url" {
  value = google_api_gateway_gateway.rv_scoring.default_hostname
}

output "gateway_id" {
  value = google_api_gateway_gateway.rv_scoring.gateway_id
}
