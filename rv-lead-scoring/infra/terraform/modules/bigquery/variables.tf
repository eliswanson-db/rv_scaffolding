variable "project_id" {
  type        = string
  description = "GCP project ID"
}

variable "region" {
  type        = string
  description = "GCP region for BigQuery datasets"
  default     = "US"
}

variable "environment" {
  type        = string
  description = "Environment name (dev, prod)"
}

variable "dataset_labels" {
  type        = map(string)
  description = "Labels applied to all datasets"
  default = {
    team    = "data-science"
    project = "rv-lead-scoring"
  }
}

variable "feature_pipeline_sa_email" {
  type        = string
  description = "Service account email for the feature pipeline"
}

variable "serving_sa_email" {
  type        = string
  description = "Service account email for the serving layer"
}
