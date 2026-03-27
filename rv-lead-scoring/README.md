# RV Lead Scoring

GCP-native MLOps Level 2 pipeline for propensity-to-purchase scoring of RV leads. Exposes a real-time REST API that any internal application (CRM, call center, web chat) can call to retrieve a customer's probability of purchasing an RV.

## Stack

BigQuery | Vertex AI | Cloud Run | API Gateway | Cloud Build | Pub/Sub | Dataflow | dbt | KFP

## Quick Start

```bash
# Infrastructure
cd infra/terraform/environments/dev
terraform init && terraform apply

# Serving API (local)
cd serving/app
pip install -r requirements.txt
uvicorn main:app --reload

# Tests
pytest serving/tests/ -v

# dbt
cd dbt
dbt deps && dbt run && dbt test
```

## API Usage

### Score a single customer

```bash
curl -X POST https://<GATEWAY_URL>/v1/score \
  -H "X-API-Key: <YOUR_KEY>" \
  -H "Content-Type: application/json" \
  -d '{"customer_id": "cust_12345"}'
```

Response:
```json
{
  "customer_id": "cust_12345",
  "propensity_score": 0.82,
  "score_band": "HIGH",
  "model_version": "xgb-v3.1",
  "top_features": [
    {"feature": "vin_pages_viewed_30d", "shap_value": 0.21},
    {"feature": "days_since_last_visit", "shap_value": -0.18}
  ],
  "scored_at": "2026-03-26T23:00:00Z"
}
```

### Score bands

| Band   | Score Range | Action                                    |
|--------|-------------|-------------------------------------------|
| HIGH   | >= 0.70     | Immediate outreach; priority in CRM queue |
| MEDIUM | 0.40 - 0.69 | Nurture sequence; targeted email campaign |
| LOW    | < 0.40      | Suppression or low-cost touchpoint only   |

### Batch scoring (up to 200 IDs)

```bash
curl -X POST https://<GATEWAY_URL>/v1/score/batch \
  -H "X-API-Key: <YOUR_KEY>" \
  -H "Content-Type: application/json" \
  -d '{"customer_ids": ["cust_001", "cust_002", "cust_003"]}'
```

## Project Structure

```
rv-lead-scoring/
├── infra/terraform/          # GCP infrastructure as code
├── pipelines/                # KFP + Airflow pipelines
├── serving/                  # FastAPI inference service
├── sql/                      # BigQuery feature/training/monitoring views
├── dbt/                      # dbt staging + identity resolution models
├── notebooks/                # Exploration and validation notebooks
└── docs/                     # Architecture docs and roadmap
```

See `docs/ROADMAP.md` for the full build roadmap and `BUILD_PLAN.md` for task-level details.
