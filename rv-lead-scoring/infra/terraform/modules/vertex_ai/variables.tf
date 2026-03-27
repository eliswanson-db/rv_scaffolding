variable "project_id" {
  type        = string
  description = "GCP project ID"
}

variable "region" {
  type        = string
  description = "GCP region for Vertex AI resources"
  default     = "us-central1"
}

variable "environment" {
  type        = string
  description = "Environment name (dev, prod)"
}

variable "bq_features_dataset" {
  type        = string
  description = "BigQuery dataset ID for Feature Store backing"
  default     = "rv_features"
}
