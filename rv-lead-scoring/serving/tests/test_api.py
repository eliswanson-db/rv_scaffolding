"""Unit tests for the RV Lead Scoring API with mocked GCP services."""

import asyncio
from unittest.mock import AsyncMock, MagicMock, patch

import pytest
from fastapi.testclient import TestClient


# Mock GCP imports before importing app
with patch.dict("sys.modules", {
    "google.cloud.aiplatform": MagicMock(),
    "google.cloud.bigquery": MagicMock(),
}):
    from main import app, score_to_band, ScoreResponse, FeatureExplanation


client = TestClient(app)

MOCK_FEATURES = {
    "days_since_last_purchase": 30,
    "purchase_count_3yr": 2,
    "total_ltv_usd": 85000.0,
    "avg_order_value": 42500.0,
    "days_since_last_service": 60,
    "sessions_30d": 12,
    "sessions_60d": 25,
    "sessions_90d": 40,
    "vin_pages_viewed_30d": 15,
    "financing_page_views_30d": 5,
    "avg_time_on_site_seconds": 180.0,
    "bounce_rate_30d": 0.2,
    "household_income_est": 95000.0,
    "zip_wealth_index": 7.5,
    "email_click_rate_90d": 0.15,
    "lead_form_submissions": 2,
    "trade_in_inquiries": 1,
}

MOCK_TOP_FEATURES = [
    FeatureExplanation(feature="vin_pages_viewed_30d", shap_value=0.21),
    FeatureExplanation(feature="days_since_last_visit", shap_value=-0.18),
    FeatureExplanation(feature="financing_page_views_30d", shap_value=0.15),
    FeatureExplanation(feature="sessions_90d", shap_value=0.11),
    FeatureExplanation(feature="total_ltv_usd", shap_value=0.09),
]


class TestScoreBandMapping:
    def test_high_band(self):
        assert score_to_band(0.82) == "HIGH"
        assert score_to_band(0.70) == "HIGH"
        assert score_to_band(1.0) == "HIGH"

    def test_medium_band(self):
        assert score_to_band(0.55) == "MEDIUM"
        assert score_to_band(0.40) == "MEDIUM"
        assert score_to_band(0.69) == "MEDIUM"

    def test_low_band(self):
        assert score_to_band(0.20) == "LOW"
        assert score_to_band(0.0) == "LOW"
        assert score_to_band(0.39) == "LOW"


class TestHealthEndpoint:
    def test_health_returns_200(self):
        response = client.get("/health")
        assert response.status_code == 200
        data = response.json()
        assert data["status"] == "healthy"
        assert "model_version" in data
        assert "timestamp" in data


class TestScoreEndpoint:
    @patch("main.fetch_features", new_callable=AsyncMock)
    @patch("main.predict", new_callable=AsyncMock)
    @patch("main.log_prediction", new_callable=AsyncMock)
    def test_score_valid_customer(self, mock_log, mock_predict, mock_fetch):
        mock_fetch.return_value = MOCK_FEATURES
        mock_predict.return_value = (0.82, MOCK_TOP_FEATURES)

        response = client.post("/v1/score", json={"customer_id": "cust_123"})
        assert response.status_code == 200
        data = response.json()
        assert data["customer_id"] == "cust_123"
        assert data["propensity_score"] == 0.82
        assert data["score_band"] == "HIGH"
        assert len(data["top_features"]) == 5
        assert "scored_at" in data
        assert "model_version" in data

    @patch("main.fetch_features", new_callable=AsyncMock)
    def test_score_missing_customer(self, mock_fetch):
        mock_fetch.return_value = None

        response = client.post("/v1/score", json={"customer_id": "nonexistent"})
        assert response.status_code == 404

    def test_score_missing_body(self):
        response = client.post("/v1/score", json={})
        assert response.status_code == 422


class TestBatchEndpoint:
    @patch("main.fetch_features", new_callable=AsyncMock)
    @patch("main.predict", new_callable=AsyncMock)
    @patch("main.log_prediction", new_callable=AsyncMock)
    def test_batch_score(self, mock_log, mock_predict, mock_fetch):
        mock_fetch.return_value = MOCK_FEATURES
        mock_predict.return_value = (0.55, MOCK_TOP_FEATURES)

        response = client.post(
            "/v1/score/batch",
            json={"customer_ids": ["c1", "c2", "c3", "c4", "c5"]},
        )
        assert response.status_code == 200
        data = response.json()
        assert len(data) == 5
        assert all(d["score_band"] == "MEDIUM" for d in data)

    def test_batch_rejects_over_200(self):
        response = client.post(
            "/v1/score/batch",
            json={"customer_ids": [f"c{i}" for i in range(201)]},
        )
        # Pydantic max_length validation
        assert response.status_code == 422
