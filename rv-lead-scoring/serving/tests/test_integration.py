"""Integration tests -- run against a live Cloud Run canary deployment.

Usage:
    GATEWAY_URL=https://... API_KEY=... pytest serving/tests/test_integration.py -v
"""

import os
import time

import pytest
import requests

GATEWAY_URL = os.environ.get("GATEWAY_URL", "")
API_KEY = os.environ.get("API_KEY", "")

pytestmark = pytest.mark.skipif(
    not GATEWAY_URL or not API_KEY,
    reason="GATEWAY_URL and API_KEY must be set for integration tests",
)


class TestIntegrationHealth:
    def test_health_endpoint(self):
        resp = requests.get(f"{GATEWAY_URL}/health")
        assert resp.status_code == 200
        assert resp.json()["status"] == "healthy"


class TestIntegrationScore:
    def test_score_with_valid_key(self):
        resp = requests.post(
            f"{GATEWAY_URL}/v1/score",
            headers={"X-API-Key": API_KEY, "Content-Type": "application/json"},
            json={"customer_id": "test_integration_customer"},
            timeout=10,
        )
        assert resp.status_code in (200, 404)  # 404 is valid if test customer doesn't exist
        if resp.status_code == 200:
            data = resp.json()
            assert "propensity_score" in data
            assert "score_band" in data
            assert data["score_band"] in ("HIGH", "MEDIUM", "LOW")

    def test_score_without_key_returns_401(self):
        resp = requests.post(
            f"{GATEWAY_URL}/v1/score",
            headers={"Content-Type": "application/json"},
            json={"customer_id": "test"},
            timeout=10,
        )
        assert resp.status_code == 401

    def test_latency_under_500ms(self):
        start = time.monotonic()
        resp = requests.post(
            f"{GATEWAY_URL}/v1/score",
            headers={"X-API-Key": API_KEY, "Content-Type": "application/json"},
            json={"customer_id": "test_latency_customer"},
            timeout=10,
        )
        latency = (time.monotonic() - start) * 1000
        assert latency < 500, f"Latency {latency:.0f}ms exceeds 500ms target"
