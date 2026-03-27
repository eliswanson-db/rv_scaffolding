# Placeholder for Phase 4+ real-time clickstream ingestion

resource "google_pubsub_topic" "web_events" {
  name    = "rv-web-events-${var.environment}"
  project = var.project_id

  message_retention_duration = "86400s"  # 1 day
}

resource "google_pubsub_subscription" "web_events_bq" {
  name    = "rv-web-events-bq-${var.environment}"
  topic   = google_pubsub_topic.web_events.id
  project = var.project_id

  ack_deadline_seconds = 60

  expiration_policy {
    ttl = ""  # never expires
  }
}

output "topic_id" {
  value = google_pubsub_topic.web_events.id
}

output "subscription_id" {
  value = google_pubsub_subscription.web_events_bq.id
}
