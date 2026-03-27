variable "project_id" {
  type        = string
  description = "GCP project ID"
}

variable "region" {
  type        = string
  description = "GCP region for Cloud Run"
  default     = "us-central1"
}

variable "environment" {
  type        = string
  description = "Environment name (dev, prod)"
}

variable "image" {
  type        = string
  description = "Container image URI for the serving app"
  default     = "gcr.io/cloudrun/placeholder"
}

variable "min_instances" {
  type        = number
  description = "Minimum Cloud Run instances (0 = scale to zero)"
  default     = 0
}

variable "max_instances" {
  type        = number
  description = "Maximum Cloud Run instances"
  default     = 10
}

variable "vertex_endpoint_id" {
  type        = string
  description = "Vertex AI endpoint ID for model predictions"
}

variable "feature_store_id" {
  type        = string
  description = "Feature Store online store ID"
}
