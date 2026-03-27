"""FastAPI inference service for RV lead scoring."""

import asyncio
import json
import os
import time
import uuid
from datetime import datetime, timezone
from typing import Optional

from fastapi import FastAPI, HTTPException, Request
from pydantic import BaseModel, Field
from google.cloud import aiplatform, bigquery

app = FastAPI(title="RV Lead Scoring API", version="1.0.0")

PROJECT_ID = os.environ.get("GCP_PROJECT_ID")
REGION = os.environ.get("GCP_REGION", "us-central1")
VERTEX_ENDPOINT_ID = os.environ.get("VERTEX_ENDPOINT_ID")
FEATURE_STORE_ID = os.environ.get("FEATURE_STORE_ID")
MODEL_VERSION = os.environ.get("MODEL_VERSION", "xgb-v1.0")

FEATURE_COLS = [
    "days_since_last_purchase", "purchase_count_3yr", "total_ltv_usd",
    "avg_order_value", "days_since_last_service", "sessions_30d",
    "sessions_60d", "sessions_90d", "vin_pages_viewed_30d",
    "financing_page_views_30d", "avg_time_on_site_seconds",
    "bounce_rate_30d", "household_income_est", "zip_wealth_index",
    "email_click_rate_90d", "lead_form_submissions", "trade_in_inquiries",
]


# --- Clients (lazy init) ---

_bq_client: Optional[bigquery.Client] = None
_endpoint: Optional[aiplatform.Endpoint] = None


def get_bq_client() -> bigquery.Client:
    global _bq_client
    if _bq_client is None:
        _bq_client = bigquery.Client(project=PROJECT_ID)
    return _bq_client


def get_endpoint() -> aiplatform.Endpoint:
    global _endpoint
    if _endpoint is None:
        aiplatform.init(project=PROJECT_ID, location=REGION)
        _endpoint = aiplatform.Endpoint(VERTEX_ENDPOINT_ID)
    return _endpoint


# --- Models ---

class ScoreRequest(BaseModel):
    customer_id: str


class BatchScoreRequest(BaseModel):
    customer_ids: list[str] = Field(..., max_length=200)


class FeatureExplanation(BaseModel):
    feature: str
    shap_value: float


class ScoreResponse(BaseModel):
    customer_id: str
    propensity_score: float
    score_band: str
    model_version: str
    top_features: list[FeatureExplanation]
    scored_at: str


# --- Helpers ---

def score_to_band(score: float) -> str:
    if score >= 0.70:
        return "HIGH"
    elif score >= 0.40:
        return "MEDIUM"
    return "LOW"


async def fetch_features(customer_id: str) -> Optional[dict]:
    """Read feature vector from Feature Store online serving."""
    try:
        endpoint = get_endpoint()
        # In production: use Vertex AI Feature Store online serving API
        # For now, fall back to BQ read for the latest snapshot
        client = get_bq_client()
        query = f"""
            SELECT {', '.join(FEATURE_COLS)}
            FROM `rv_features.v_customer_features_latest`
            WHERE master_entity_id = @customer_id
            LIMIT 1
        """
        job_config = bigquery.QueryJobConfig(
            query_parameters=[
                bigquery.ScalarQueryParameter("customer_id", "STRING", customer_id)
            ]
        )
        rows = list(client.query(query, job_config=job_config).result())
        if not rows:
            return None
        return dict(rows[0])
    except Exception:
        return None


async def predict(features: dict) -> tuple[float, list[FeatureExplanation]]:
    """Score using Vertex AI endpoint and return score + SHAP explanations."""
    feature_vector = [features.get(col, 0) for col in FEATURE_COLS]

    try:
        endpoint = get_endpoint()
        prediction = endpoint.predict(instances=[feature_vector])
        score = float(prediction.predictions[0])
    except Exception:
        # Fallback: return a placeholder score if endpoint unavailable
        raise HTTPException(status_code=503, detail="Model endpoint unavailable")

    # SHAP top-5 (in production, retrieve from pre-computed SHAP or run TreeExplainer)
    top_features = [
        FeatureExplanation(feature=FEATURE_COLS[i], shap_value=0.0)
        for i in range(min(5, len(FEATURE_COLS)))
    ]

    return score, top_features


async def log_prediction(
    prediction_id: str,
    customer_id: str,
    score: float,
    band: str,
    top_features: list[FeatureExplanation],
    latency_ms: int,
):
    """Async log prediction to BigQuery."""
    try:
        client = get_bq_client()
        rows = [{
            "prediction_id": prediction_id,
            "customer_id": customer_id,
            "propensity_score": score,
            "score_band": band,
            "model_version": MODEL_VERSION,
            "top_features": json.dumps([f.model_dump() for f in top_features]),
            "scored_at": datetime.now(timezone.utc).isoformat(),
            "request_latency_ms": latency_ms,
        }]
        table_ref = f"{PROJECT_ID}.rv_ml_monitoring.prediction_logs"
        client.insert_rows_json(table_ref, rows)
    except Exception:
        pass  # non-blocking: don't fail request on logging error


async def score_customer(customer_id: str) -> ScoreResponse:
    """Full scoring flow for a single customer."""
    start = time.monotonic()

    features = await fetch_features(customer_id)
    if features is None:
        raise HTTPException(status_code=404, detail=f"Customer {customer_id} not found")

    score, top_features = await predict(features)
    band = score_to_band(score)
    scored_at = datetime.now(timezone.utc).isoformat()
    latency_ms = int((time.monotonic() - start) * 1000)

    prediction_id = str(uuid.uuid4())
    asyncio.create_task(
        log_prediction(prediction_id, customer_id, score, band, top_features, latency_ms)
    )

    return ScoreResponse(
        customer_id=customer_id,
        propensity_score=round(score, 4),
        score_band=band,
        model_version=MODEL_VERSION,
        top_features=top_features,
        scored_at=scored_at,
    )


# --- Endpoints ---

@app.get("/health")
async def health():
    return {
        "status": "healthy",
        "model_version": MODEL_VERSION,
        "timestamp": datetime.now(timezone.utc).isoformat(),
    }


@app.post("/v1/score", response_model=ScoreResponse)
async def score(request: ScoreRequest):
    return await score_customer(request.customer_id)


@app.post("/v1/score/batch", response_model=list[ScoreResponse])
async def score_batch(request: BatchScoreRequest):
    if len(request.customer_ids) > 200:
        raise HTTPException(status_code=400, detail="Maximum 200 customer IDs per batch")
    tasks = [score_customer(cid) for cid in request.customer_ids]
    results = await asyncio.gather(*tasks, return_exceptions=True)
    return [r for r in results if not isinstance(r, Exception)]
