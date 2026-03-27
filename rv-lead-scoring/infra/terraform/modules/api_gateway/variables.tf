variable "project_id" {
  type        = string
  description = "GCP project ID"
}

variable "region" {
  type        = string
  description = "GCP region"
  default     = "us-central1"
}

variable "environment" {
  type        = string
  description = "Environment name (dev, prod)"
}

variable "cloud_run_service_url" {
  type        = string
  description = "Cloud Run service URL to route traffic to"
}
