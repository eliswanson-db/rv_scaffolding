terraform {
  required_version = ">= 1.5"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
    google-beta = {
      source  = "hashicorp/google-beta"
      version = "~> 5.0"
    }
  }

  backend "gcs" {
    bucket = "rv-lead-scoring-tfstate-dev"
    prefix = "terraform/state"
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
}

provider "google-beta" {
  project = var.project_id
  region  = var.region
}

variable "project_id" {
  type = string
}

variable "region" {
  type    = string
  default = "us-central1"
}

locals {
  environment = "dev"
}

# --- BigQuery ---
module "bigquery" {
  source = "../../modules/bigquery"

  project_id                = var.project_id
  region                    = "US"
  environment               = local.environment
  feature_pipeline_sa_email = module.vertex_ai.pipelines_sa_email
  serving_sa_email          = module.cloud_run.serving_sa_email
}

# --- Vertex AI ---
module "vertex_ai" {
  source = "../../modules/vertex_ai"

  project_id           = var.project_id
  region               = var.region
  environment          = local.environment
  bq_features_dataset  = module.bigquery.features_dataset_id
}

# --- Cloud Run ---
module "cloud_run" {
  source = "../../modules/cloud_run"

  project_id          = var.project_id
  region              = var.region
  environment         = local.environment
  min_instances       = 0
  max_instances       = 3
  vertex_endpoint_id  = module.vertex_ai.endpoint_id
  feature_store_id    = module.vertex_ai.feature_store_id
}

# --- API Gateway ---
module "api_gateway" {
  source = "../../modules/api_gateway"

  project_id            = var.project_id
  region                = var.region
  environment           = local.environment
  cloud_run_service_url = module.cloud_run.service_url
}

# --- Pub/Sub ---
module "pubsub" {
  source = "../../modules/pubsub"

  project_id  = var.project_id
  environment = local.environment
}

# --- Outputs ---
output "api_gateway_url" {
  value = module.api_gateway.gateway_url
}

output "cloud_run_url" {
  value = module.cloud_run.service_url
}
