# RV Lead Scoring -- Build Roadmap

This roadmap synthesizes the planning documents in this repo:
- **Architecture Document & Build Guide** -- detailed technical architecture for the core scoring API
- **Data Science Roadmap on GCP** -- strategic multi-project AI roadmap for the RV dealership

---

## Stream 1: Core Lead Scoring System (Weeks 1--12)

The primary deliverable: a production GCP-native REST API that returns a propensity-to-purchase score for any customer ID.

### Phase 1 -- Infrastructure Bootstrap (Weeks 1--2)

**Goal:** All GCP resources provisioned and accessible via Terraform.

- Scaffold the repo per the proposed structure
- `infra/terraform/modules/bigquery/` -- Create 3 BQ datasets: `rv_staging`, `rv_features`, `rv_ml_monitoring`; staging tables with schemas for transactions, personas, identity_map
- `infra/terraform/modules/vertex_ai/` -- Provision Vertex AI Feature Store (BQ-backed), Vertex AI endpoint, Model Monitoring job skeleton
- `infra/terraform/modules/api_gateway/` -- API Gateway with OpenAPI spec, API key provisioning
- `infra/terraform/modules/cloud_run/` -- Cloud Run service + service account with least-privilege IAM
- `infra/terraform/modules/pubsub/` -- Pub/Sub topic for future streaming (placeholder)
- `infra/terraform/environments/dev/` and `prod/` -- tfvars for each environment
- `cloudbuild.yaml` -- Skeleton CI/CD pipeline (lint + test stages only)
- `.github/workflows/ci.yml` -- PR linting + unit tests

**Acceptance Criteria:**
- `terraform apply` succeeds in dev
- BQ datasets visible in console
- Cloud Run responds to health check

---

### Phase 2 -- Data Pipeline (Weeks 3--4)

**Goal:** Snowflake data lands in BigQuery nightly; identity resolution produces `master_entity_id`.

- `dbt/models/staging/stg_transactions.sql` -- Snowflake transactions to BQ staging
- `dbt/models/staging/stg_customer_personas.sql` -- Snowflake personas to BQ staging
- `dbt/models/intermediate/int_identity_resolution.sql` -- Deterministic matching (email hash, phone hash, ZIP+name) producing `master_entity_id` mapping table
- Cloud Composer DAG: nightly Snowflake `COPY INTO @gcs_stage` (Parquet) -> `bq load` into staging tables, with high-water timestamp tracking
- GA4 BigQuery export validation (native, no migration needed)
- Data quality checks (null rates, referential integrity) in dbt tests

**Acceptance Criteria:**
- Nightly DAG completes green
- `master_entity_id` covers at least 40% of records
- dbt tests pass

---

### Phase 3 -- Feature Engineering (Weeks 5--6)

**Goal:** 19-feature feature view validated; Feature Store online-serving operational.

- `sql/features/v_customer_features_latest.sql` -- Master feature view combining:
  - **RFM features:** days since last purchase, purchase count (3yr), total LTV
  - **Behavioral features:** sessions 30/60/90d, VIN pages viewed, financing page views, bounce rate, time on site
  - **Persona/demographic features:** age bracket, income, ZIP wealth index, persona segment
  - **Engagement features:** email click rates, lead form submissions, trade-in inquiries
  - **Temporal features:** season, days until next RV show
- `pipelines/feature_engineering/pipeline.py` -- KFP pipeline: BQ feature computation -> Feature Store ingest
- `notebooks/01_feature_validation.ipynb` -- Distribution plots, null rates, correlation matrix
- Register entity `customer` keyed on `master_entity_id` in Vertex AI Feature Store

**Acceptance Criteria:**
- Feature Store online read returns feature vector in < 100ms
- No feature with > 20% null rate
- 19 features registered

---

### Phase 4 -- Model Training (Weeks 7--8)

**Goal:** XGBoost model with AUC > 0.72; SHAP explanations working; champion/challenger framework in place.

- `sql/training_views/v_training_dataset.sql` -- Point-in-time correct training view (features at T, label `purchased_90d` at T+90d, 18-month lookback)
- `sql/training_views/bqml_logistic_baseline.sql` -- BQML logistic regression baseline
- `pipelines/training/pipeline.py` -- KFP DAG: class balance check -> XGBoost train (with `scale_pos_weight`) -> AUC threshold eval -> model registration + endpoint deploy
- SHAP explainer integrated into training pipeline; top-5 features stored per prediction
- Vertex AI Experiments tracking for all runs
- `notebooks/02_model_exploration.ipynb` -- ROC curve, SHAP summary, calibration plot

**Acceptance Criteria:**
- XGBoost AUC > 0.72 on held-out test
- BQML baseline logged as champion comparison
- Model registered in Vertex AI Model Registry

---

### Phase 5 -- Serving API (Weeks 9--10)

**Goal:** Cloud Run live; API Gateway callable; Cloud Build green end-to-end.

- `serving/app/main.py` -- FastAPI with endpoints:
  - `POST /v1/score` -- single customer scoring (Feature Store read -> model predict -> SHAP top-5 -> log to BQ)
  - `POST /v1/score/batch` -- up to 200 customer_ids
  - `GET /health` -- liveness probe
- `serving/app/Dockerfile` + `serving/app/requirements.txt`
- `serving/tests/test_api.py` -- Unit tests with mocked Feature Store + endpoint
- `serving/tests/test_integration.py` -- Integration tests against canary Cloud Run revision
- Full `cloudbuild.yaml`: lint -> unit tests -> container build -> Artifact Registry push -> canary deploy (0% traffic) -> smoke test -> promote to 100%
- API Gateway wired to Cloud Run with API key auth + rate limiting

**API Contract:**

Single score request:
```json
POST /v1/score
{ "customer_id": "cust_12345" }
```

Response:
```json
{
  "customer_id": "cust_12345",
  "propensity_score": 0.82,
  "score_band": "HIGH",
  "model_version": "xgb-v3.1",
  "top_features": [
    { "feature": "vin_pages_viewed_30d",    "shap_value":  0.21 },
    { "feature": "days_since_last_visit",    "shap_value": -0.18 },
    { "feature": "financing_page_views_30d", "shap_value":  0.15 },
    { "feature": "sessions_90d",             "shap_value":  0.11 },
    { "feature": "total_ltv_usd",            "shap_value":  0.09 }
  ],
  "scored_at": "2026-03-26T23:00:00Z"
}
```

Score bands:
- **HIGH** (>= 0.70) -- Immediate outreach; priority in CRM queue
- **MEDIUM** (0.40 -- 0.69) -- Nurture sequence; targeted email campaign
- **LOW** (< 0.40) -- Suppression or low-cost touchpoint only

**Acceptance Criteria:**
- `POST /v1/score` returns valid JSON with score, band, model_version, top_features, scored_at
- Cloud Build pipeline green on merge to main
- API Gateway URL stable across deploys

---

### Phase 6 -- Monitoring (Weeks 11--12)

**Goal:** Drift alerts active; model performance dashboard live.

- `pipelines/monitoring/drift_check.py` -- Daily Vertex AI Model Monitoring job; Jensen-Shannon divergence > 0.1 triggers Cloud Monitoring alert
- `sql/monitoring/hourly_prediction_stats.sql` + `daily_score_distribution.sql`
- Looker Studio dashboard: prediction volume, score band distribution over time, feature drift heatmap, model accuracy (once 90-day label window closes)
- Cloud Monitoring alerts with PagerDuty integration
- Champion/challenger auto-evaluation: weekly pipeline deploys new model only if AUC improves

**Acceptance Criteria:**
- Drift alert fires when synthetic drift is injected
- Looker dashboard loads with live data
- Prediction logs flowing to `rv_ml_monitoring.prediction_logs`

---

## Stream 2: Strategic AI/DS Projects (Post-Launch)

Follow-on projects ordered by priority from the Roadmap PDF. Each builds on the data infrastructure from Stream 1.

### Wave 1 -- Quick Wins (Weeks 13--16)

| Project | Description | GCP Services | Effort |
|---------|-------------|--------------|--------|
| GenAI Sales Enablement | Gemini-powered draft follow-up emails personalized with browsed RV models, trade-in details, financing offers; AI chat intake widget; call summarization | Vertex AI Agent Builder, Gemini API, Cloud Run | Low-Medium |
| Sentiment / VOC Dashboard | Ingest Google reviews, DealerRater, post-sale surveys; classify sentiment + extract topics; aggregate by location/brand/time | BigQuery ML (NLP), Gemini, Cloud Functions, Looker Studio | Low |

### Wave 2 -- High-Value Models (Weeks 17--24)

| Project | Description | GCP Services | Effort |
|---------|-------------|--------------|--------|
| Customer Lifetime Value (CLV) | Two-component model: purchase frequency (BG/NBD) x avg order value. Tier customers Platinum/Gold/Silver/Bronze, surface in CRM | BigQuery ML, Vertex AI Pipelines, Looker Studio | Medium |
| Service Churn Prediction | Binary classification on service visit gaps, shrinking orders, complaints. Monthly scoring fed into CRM re-engagement. Consider survival analysis (Cox PH) | BigQuery ML, Vertex AI Pipelines, Cloud Scheduler | Medium |
| Customer Segmentation / RFM | K-Means clustering in BigQuery ML on RFM scores. Profile clusters, name them, operationalize in CRM | BigQuery ML, Looker Studio | Low |

### Wave 3 -- Advanced Analytics (Weeks 25--36)

| Project | Description | GCP Services | Effort |
|---------|-------------|--------------|--------|
| Dynamic Pricing | Price elasticity model per unit; competitor data; optimize expected revenue within days-on-lot constraints. Looker dashboard for GM approval | BigQuery, Vertex AI, Cloud Scheduler, Looker | Medium |
| Uplift Modeling | CausalML uplift trees / causal forests to find "Persuadables" vs "Sure Things." Requires A/B test data from Wave 2 | Vertex AI Custom Training, BigQuery, Vertex AI Experiments | Medium-High |
| Demand Forecasting | ARIMA_PLUS in BigQuery ML + external regressors (housing starts, fuel prices, RV show calendar). Monthly planning dashboard | BigQuery ML, Vertex AI AutoML Forecasting, Looker | Medium |

### Wave 4 -- Real-Time and Recommendation (Weeks 37--48)

| Project | Description | GCP Services | Effort |
|---------|-------------|--------------|--------|
| Real-Time Intent Scoring | Pub/Sub event stream from website -> Dataflow session aggregation -> online Feature Store read -> real-time score to personalization layer | Pub/Sub, Dataflow, Vertex AI Feature Store, Cloud Run | High |
| Next Best Action / Recommendations | Collaborative filtering + content-based + LTV-aware ranking. Two-tower neural network or Vertex AI Recommendation Engine | Vertex AI Custom Training/Recommendation Engine, Cloud Run | High |

---

## Cross-Cutting Concerns

### Identity Resolution
Invest 30--40% of Phase 1/2 time here. Start deterministic (email hash, phone hash), layer probabilistic (BigQuery Entity Resolution Framework). Even 60--70% linkage rate is sufficient for high-quality training data.

### Single Customer View
`master_entity_id` is the canonical spine for all models and reporting. Updated nightly by the Snowflake sync pipeline, maintained under strict data governance.

### MLOps Level 2
CI/CD for ML from the start via Cloud Build. Champion/challenger testing. Automated retraining triggers on drift detection. Teams that build this early ship models 3--5x faster.

### Security and Compliance
- Least-privilege IAM per service account
- BigQuery column-level encryption for PII
- VPC Service Controls around BQ and Vertex AI
- Cloud Audit Logs enabled for CCPA compliance

### Leadership Visibility
Every model gets a Looker Studio dashboard. Impact measured by sales-qualified conversion rates and pipeline value, not model AUC alone.

---

## Repository Structure (Target)

```
rv-lead-scoring/
├── README.md
├── cloudbuild.yaml
├── .github/workflows/ci.yml
├── infra/terraform/
│   ├── modules/
│   │   ├── bigquery/
│   │   ├── cloud_run/
│   │   ├── vertex_ai/
│   │   ├── api_gateway/
│   │   └── pubsub/
│   └── environments/
│       ├── dev/
│       └── prod/
├── pipelines/
│   ├── feature_engineering/pipeline.py
│   ├── training/pipeline.py
│   └── monitoring/drift_check.py
├── serving/
│   ├── app/
│   │   ├── main.py
│   │   ├── requirements.txt
│   │   └── Dockerfile
│   └── tests/
│       ├── test_api.py
│       └── test_integration.py
├── sql/
│   ├── features/v_customer_features_latest.sql
│   ├── training_views/
│   │   ├── v_training_dataset.sql
│   │   └── bqml_logistic_baseline.sql
│   └── monitoring/
│       ├── hourly_prediction_stats.sql
│       └── daily_score_distribution.sql
├── dbt/
│   ├── models/staging/
│   │   ├── stg_transactions.sql
│   │   └── stg_customer_personas.sql
│   └── models/intermediate/
│       └── int_identity_resolution.sql
├── notebooks/
│   ├── 01_feature_validation.ipynb
│   └── 02_model_exploration.ipynb
└── docs/
    └── ROADMAP.md
```
