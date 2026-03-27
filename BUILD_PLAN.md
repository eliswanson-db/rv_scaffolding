# RV Lead Scoring -- Detailed Build Plan (Phases 1--5)

This document breaks each phase into specific, actionable tasks with file paths, dependencies, and acceptance criteria. Work through one phase at a time; commit each passing phase as a tagged release.

---

## Phase 1 -- Infrastructure Bootstrap (Weeks 1--2)

### 1.1 Scaffold Repository

**Tasks:**
- [ ] Initialize git repo with `README.md`, `.gitignore` (Terraform, Python, dbt, IDE files), `LICENSE`
- [ ] Create directory tree per target structure (infra/, pipelines/, serving/, sql/, dbt/, notebooks/, docs/)
- [ ] Create `requirements.txt` at repo root with pinned versions for dev tooling (terraform-local, pytest, ruff, black)
- [ ] Create `docs/ROADMAP.md` (copy from this repo's ROADMAP.md)

### 1.2 Terraform -- BigQuery

**File:** `infra/terraform/modules/bigquery/main.tf`

**Resources:**
- [ ] `google_bigquery_dataset.rv_staging` -- staging dataset for Snowflake-sourced data
- [ ] `google_bigquery_dataset.rv_features` -- computed features and feature snapshots
- [ ] `google_bigquery_dataset.rv_ml_monitoring` -- prediction logs, drift scores
- [ ] `google_bigquery_table.transactions` in `rv_staging` -- schema: `transaction_id STRING, customer_id STRING, purchase_date DATE, product_category STRING, amount FLOAT64, channel STRING`
- [ ] `google_bigquery_table.customer_personas` in `rv_staging` -- schema: `customer_id STRING, persona_segment STRING, age_bracket STRING, household_income_est FLOAT64, family_size INT64, zip_code STRING, homeowner BOOL`
- [ ] `google_bigquery_table.identity_map` in `rv_staging` -- schema: `master_entity_id STRING, snowflake_customer_id STRING, ga4_client_id STRING, email_hash STRING, phone_hash STRING, created_at TIMESTAMP, updated_at TIMESTAMP`
- [ ] `google_bigquery_table.prediction_logs` in `rv_ml_monitoring` -- schema: `prediction_id STRING, customer_id STRING, propensity_score FLOAT64, score_band STRING, model_version STRING, top_features JSON, scored_at TIMESTAMP, request_latency_ms INT64`
- [ ] IAM bindings for service accounts (feature pipeline SA, serving SA)

**Variables:** `infra/terraform/modules/bigquery/variables.tf` -- project_id, region, dataset_labels

### 1.3 Terraform -- Vertex AI

**File:** `infra/terraform/modules/vertex_ai/main.tf`

**Resources:**
- [ ] `google_vertex_ai_feature_store` -- BQ-backed, entity type `customer`, key `master_entity_id`
- [ ] `google_vertex_ai_endpoint` -- regional endpoint for XGBoost model serving
- [ ] `google_vertex_ai_model_monitoring_job` -- placeholder config (drift threshold 0.1, daily schedule)
- [ ] Service account for Vertex AI Pipelines with roles: `roles/aiplatform.user`, `roles/bigquery.dataEditor`, `roles/storage.objectAdmin`

### 1.4 Terraform -- Cloud Run + API Gateway

**File:** `infra/terraform/modules/cloud_run/main.tf`

- [ ] `google_cloud_run_v2_service` -- service name `rv-lead-scoring-api`, min instances 0, max instances 10, CPU 1, memory 512Mi
- [ ] Service account with roles: `roles/aiplatform.user` (Feature Store + endpoint), `roles/bigquery.dataEditor` (prediction logs)
- [ ] Allow unauthenticated invocations disabled (API key via Gateway only)

**File:** `infra/terraform/modules/api_gateway/main.tf`

- [ ] `google_api_gateway_api` + `google_api_gateway_api_config` with OpenAPI 3.0 spec
- [ ] API key requirement on all `/v1/*` paths
- [ ] Rate limiting: 100 requests/minute per key
- [ ] `google_api_gateway_gateway` with stable URL

**File:** `infra/terraform/modules/api_gateway/openapi.yaml`

- [ ] OpenAPI spec defining `POST /v1/score`, `POST /v1/score/batch`, `GET /health`

### 1.5 Terraform -- Pub/Sub (Placeholder)

**File:** `infra/terraform/modules/pubsub/main.tf`

- [ ] `google_pubsub_topic.web_events` -- topic for future real-time clickstream
- [ ] `google_pubsub_subscription.web_events_bq` -- placeholder subscription

### 1.6 Terraform -- Environments

- [ ] `infra/terraform/environments/dev/main.tf` -- calls all modules with dev-sized params (small machine types, no HA, dev project ID)
- [ ] `infra/terraform/environments/dev/terraform.tfvars` -- `project_id`, `region`, `environment = "dev"`
- [ ] `infra/terraform/environments/prod/main.tf` -- calls all modules with prod params (autoscaling, multi-region)
- [ ] `infra/terraform/environments/prod/terraform.tfvars`

### 1.7 CI/CD Skeleton

**File:** `cloudbuild.yaml`

```yaml
steps:
  - id: lint
    name: python:3.11
    entrypoint: pip
    args: ['install', 'ruff', '&&', 'ruff', 'check', '.']
  - id: test
    name: python:3.11
    entrypoint: pytest
    args: ['serving/tests/', '-v']
```

**File:** `.github/workflows/ci.yml`

- [ ] Trigger on PR to main
- [ ] Steps: checkout, setup-python, install deps, ruff lint, pytest

### Phase 1 Acceptance Checklist

- [ ] `terraform plan` shows expected resources for dev environment
- [ ] `terraform apply` succeeds in dev (or passes `plan` if no GCP project yet)
- [ ] BQ datasets `rv_staging`, `rv_features`, `rv_ml_monitoring` exist with correct tables
- [ ] Cloud Run service responds to `GET /health` with 200
- [ ] API Gateway URL resolves and returns 401 without API key
- [ ] GitHub Actions CI workflow passes on a test PR

---

## Phase 2 -- Data Pipeline (Weeks 3--4)

### 2.1 dbt Project Setup

- [ ] `dbt/dbt_project.yml` -- project name `rv_lead_scoring`, profile `bigquery`, vars for `staging_dataset`, `features_dataset`
- [ ] `dbt/profiles.yml` (gitignored) -- BigQuery connection with service account JSON key
- [ ] `dbt/packages.yml` -- `dbt-utils`, `dbt-expectations` for data quality

### 2.2 Staging Models

**File:** `dbt/models/staging/stg_transactions.sql`

- [ ] Source: `rv_staging.transactions`
- [ ] Transformations: cast dates, normalize `product_category` values, deduplicate on `transaction_id`
- [ ] dbt test: `unique(transaction_id)`, `not_null(customer_id, purchase_date, amount)`

**File:** `dbt/models/staging/stg_customer_personas.sql`

- [ ] Source: `rv_staging.customer_personas`
- [ ] Transformations: normalize `persona_segment` to enum values (Adventure Family, Active Retiree, Digital Nomad, Adventurer/Boondocker), cast income
- [ ] dbt test: `accepted_values(persona_segment, [...])`, `not_null(customer_id)`

### 2.3 Identity Resolution

**File:** `dbt/models/intermediate/int_identity_resolution.sql`

- [ ] Deterministic matching pass 1: exact email_hash join between Snowflake CRM and GA4 user properties
- [ ] Deterministic matching pass 2: exact phone_hash join for unmatched records
- [ ] Deterministic matching pass 3: ZIP code + normalized last name for remaining unmatched
- [ ] Output: `master_entity_id` (UUID), mapped source IDs, match method, confidence score
- [ ] dbt test: `unique(master_entity_id)`, coverage metric (% of source records resolved)
- [ ] dbt macro: `generate_master_entity_id()` for consistent ID generation

### 2.4 Cloud Composer DAG

**File:** `pipelines/ingestion/snowflake_to_bq_dag.py`

- [ ] DAG ID: `rv_snowflake_incremental_sync`
- [ ] Schedule: daily at 02:00 UTC
- [ ] Tasks:
  1. `get_watermark` -- read last sync timestamp from BQ metadata table
  2. `export_transactions` -- Snowflake `COPY INTO @gcs_stage` for records > watermark
  3. `export_personas` -- same for persona table
  4. `load_transactions_to_bq` -- `bq load` from GCS Parquet into staging
  5. `load_personas_to_bq` -- same
  6. `run_dbt` -- trigger `dbt run --models staging intermediate`
  7. `update_watermark` -- write new high-water timestamp
- [ ] Error handling: task retries (3x with 5min backoff), Slack alert on DAG failure
- [ ] Airflow variables: `snowflake_conn_id`, `gcs_bucket`, `bq_project`

### 2.5 GA4 Export Validation

- [ ] SQL query to validate GA4 BQ export is flowing: check `analytics_XXXXXX.events_*` table exists and has recent data
- [ ] dbt source freshness check on GA4 events table (warn > 2 days, error > 5 days)

### Phase 2 Acceptance Checklist

- [ ] DAG runs end-to-end in dev (can use sample data export if no Snowflake access)
- [ ] `dbt test` passes on all staging and intermediate models
- [ ] `master_entity_id` coverage >= 40% of total source records
- [ ] Watermark metadata table tracks sync timestamps correctly
- [ ] GA4 source freshness check passes

---

## Phase 3 -- Feature Engineering (Weeks 5--6)

### 3.1 Master Feature View

**File:** `sql/features/v_customer_features_latest.sql`

BigQuery view joining all feature families on `master_entity_id`:

- [ ] **RFM features (5):**
  - `days_since_last_purchase` -- DATEDIFF from most recent transaction
  - `purchase_count_3yr` -- COUNT of purchases in last 3 years
  - `total_ltv_usd` -- SUM of all transaction amounts
  - `avg_order_value` -- AVG transaction amount
  - `days_since_last_service` -- DATEDIFF from most recent service visit

- [ ] **Behavioral features (7):**
  - `sessions_30d`, `sessions_60d`, `sessions_90d` -- COUNT of GA4 sessions
  - `vin_pages_viewed_30d` -- COUNT of VIN detail page views
  - `financing_page_views_30d` -- COUNT of financing/pricing page views
  - `avg_time_on_site_seconds` -- AVG session duration
  - `bounce_rate_30d` -- % of single-page sessions

- [ ] **Persona/demographic features (4):**
  - `age_bracket` -- from persona data
  - `household_income_est` -- from persona data
  - `zip_wealth_index` -- derived from ZIP code
  - `persona_segment` -- one-hot or ordinal encoded

- [ ] **Engagement features (3):**
  - `email_click_rate_90d` -- clicks / emails sent
  - `lead_form_submissions` -- COUNT
  - `trade_in_inquiries` -- COUNT

### 3.2 Feature Store Registration

**File:** `pipelines/feature_engineering/pipeline.py`

KFP pipeline with components:

- [ ] `compute_features` -- Execute `v_customer_features_latest.sql`, write to `rv_features.customer_features_snapshot` partitioned by snapshot_date
- [ ] `validate_features` -- Run null rate checks (< 20% per feature), range checks, row count sanity
- [ ] `ingest_to_feature_store` -- Register/update entity `customer` in Vertex AI Feature Store from the BQ snapshot table
- [ ] Pipeline scheduled via Cloud Scheduler: nightly at 04:00 UTC (after ingestion DAG)

### 3.3 Validation Notebook

**File:** `notebooks/01_feature_validation.ipynb`

- [ ] Load latest feature snapshot from BQ
- [ ] Distribution histograms for all 19 features
- [ ] Null rate bar chart
- [ ] Correlation heatmap
- [ ] Feature vs. target (purchase) distribution comparison
- [ ] Outlier detection (IQR method) for numeric features

### 3.4 Feature Store Online Serving Test

- [ ] Script to call Feature Store online serving API with a test `master_entity_id`
- [ ] Validate response contains all 19 features
- [ ] Measure and log p50/p99 latency (target: < 100ms p99)

### Phase 3 Acceptance Checklist

- [ ] `v_customer_features_latest` returns data for all resolved entities
- [ ] No feature has > 20% null rate
- [ ] Feature Store online read returns 19 features in < 100ms (p99)
- [ ] Nightly KFP pipeline completes successfully
- [ ] Validation notebook runs without errors and plots look reasonable

---

## Phase 4 -- Model Training (Weeks 7--8)

### 4.1 Training Dataset

**File:** `sql/training_views/v_training_dataset.sql`

- [ ] Point-in-time correct construction:
  - Features computed at snapshot date T
  - Label `purchased_90d`: 1 if customer purchased within T to T+90d, else 0
  - Feature window: 18 months prior to T
  - Exclude customers with < 30 days of history
- [ ] Class balance reporting: expected ~5-10% positive rate for RV purchases
- [ ] Train/validation/test split via deterministic hash on `master_entity_id` (70/15/15)

### 4.2 Baseline Model

**File:** `sql/training_views/bqml_logistic_baseline.sql`

- [ ] `CREATE OR REPLACE MODEL rv_features.logistic_baseline OPTIONS(model_type='LOGISTIC_REG', auto_class_weights=TRUE)`
- [ ] Evaluate with `ML.EVALUATE` -- log AUC, precision, recall, F1
- [ ] `ML.FEATURE_IMPORTANCE` -- log top features for comparison with XGBoost

### 4.3 XGBoost Training Pipeline

**File:** `pipelines/training/pipeline.py`

KFP pipeline components:

- [ ] `check_class_balance` -- Query label distribution; abort if positive class < 1% or > 30%
- [ ] `train_xgboost` -- Train XGBoost classifier:
  - `scale_pos_weight` = negative_count / positive_count
  - Hyperparameters: `max_depth=6, learning_rate=0.1, n_estimators=300, subsample=0.8, colsample_bytree=0.8`
  - 5-fold stratified cross-validation
  - SHAP TreeExplainer attached; compute and store SHAP values for validation set
- [ ] `evaluate_model` -- Compute AUC, precision@0.7, recall@0.7 on held-out test set; gate: AUC > 0.72
- [ ] `register_model` -- Upload model artifact to Vertex AI Model Registry with metadata (AUC, training date, feature list, hyperparams)
- [ ] `deploy_model` -- Deploy to Vertex AI endpoint; traffic split: 0% canary initially

### 4.4 Experiment Tracking

- [ ] All training runs logged to Vertex AI Experiments
- [ ] Metrics: AUC, precision, recall, F1, calibration error, log loss
- [ ] Artifacts: SHAP summary plot, ROC curve, calibration curve, confusion matrix
- [ ] Compare XGBoost vs. logistic baseline side-by-side

### 4.5 Exploration Notebook

**File:** `notebooks/02_model_exploration.ipynb`

- [ ] ROC curve with AUC annotation (both models)
- [ ] Precision-recall curve
- [ ] SHAP summary plot (beeswarm) for XGBoost
- [ ] SHAP dependence plots for top-5 features
- [ ] Calibration plot (predicted probability vs. actual purchase rate)
- [ ] Score distribution histogram with band thresholds marked

### Phase 4 Acceptance Checklist

- [ ] Training view is point-in-time correct (no look-ahead leakage verified by date audit)
- [ ] XGBoost AUC > 0.72 on held-out test set
- [ ] Logistic baseline AUC logged for comparison
- [ ] Model registered in Vertex AI Model Registry with full metadata
- [ ] SHAP values computed and stored; top-5 features retrievable per prediction
- [ ] All runs tracked in Vertex AI Experiments

---

## Phase 5 -- Serving API (Weeks 9--10)

### 5.1 FastAPI Application

**File:** `serving/app/main.py`

- [ ] `POST /v1/score` endpoint:
  1. Validate request body (`customer_id: str`, required)
  2. Read feature vector from Vertex AI Feature Store online serving
  3. Send feature vector to Vertex AI endpoint for XGBoost prediction
  4. Compute SHAP top-5 features from pre-computed SHAP values (or local TreeExplainer)
  5. Map score to band: HIGH >= 0.70, MEDIUM 0.40--0.69, LOW < 0.40
  6. Async log prediction to BQ `rv_ml_monitoring.prediction_logs`
  7. Return JSON response

- [ ] `POST /v1/score/batch` endpoint:
  1. Accept array of up to 200 `customer_id`s
  2. Parallel Feature Store reads
  3. Batch predict
  4. Return array of score objects

- [ ] `GET /health` endpoint:
  - Returns 200 with `{"status": "healthy", "model_version": "...", "timestamp": "..."}`

- [ ] API key validation middleware (reads key from `X-API-Key` header, validates against secret in Secret Manager)

- [ ] Error handling:
  - 404 if customer_id not found in Feature Store
  - 503 if model endpoint is unavailable
  - 429 if rate limit exceeded (handled by API Gateway, but graceful handling in app)

**File:** `serving/app/requirements.txt`

```
fastapi==0.115.*
uvicorn[standard]==0.34.*
google-cloud-aiplatform==1.78.*
google-cloud-bigquery==3.29.*
google-cloud-secret-manager==2.22.*
xgboost==2.1.*
shap==0.46.*
pydantic==2.10.*
```

**File:** `serving/app/Dockerfile`

```dockerfile
FROM python:3.11-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY . .
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8080"]
```

### 5.2 Unit Tests

**File:** `serving/tests/test_api.py`

- [ ] Test `POST /v1/score` with mocked Feature Store + endpoint -- returns valid response schema
- [ ] Test score band mapping: 0.82 -> HIGH, 0.55 -> MEDIUM, 0.20 -> LOW
- [ ] Test missing customer_id returns 404
- [ ] Test batch endpoint with 5 IDs
- [ ] Test batch endpoint rejects > 200 IDs
- [ ] Test health endpoint returns model version

### 5.3 Integration Tests

**File:** `serving/tests/test_integration.py`

- [ ] Deploy canary revision to Cloud Run (0% traffic)
- [ ] Send real request through API Gateway with valid API key
- [ ] Verify response schema and latency < 500ms
- [ ] Verify prediction log appears in BQ within 60 seconds
- [ ] Send request with invalid API key, verify 401

### 5.4 Cloud Build CI/CD

**File:** `cloudbuild.yaml` (full version)

Pipeline stages:
1. **lint** -- `ruff check .`
2. **unit-test** -- `pytest serving/tests/test_api.py -v`
3. **build** -- `docker build -t gcr.io/$PROJECT_ID/rv-lead-scoring:$SHORT_SHA serving/app/`
4. **push** -- Push to Artifact Registry
5. **canary-deploy** -- `gcloud run deploy rv-lead-scoring-api --image=... --no-traffic --tag=canary`
6. **smoke-test** -- `curl` canary URL health endpoint + score endpoint with test customer
7. **promote** -- `gcloud run services update-traffic rv-lead-scoring-api --to-latest`

### 5.5 API Gateway Wiring

- [ ] Update `infra/terraform/modules/api_gateway/openapi.yaml` with Cloud Run backend URL
- [ ] Verify stable Gateway URL persists across Cloud Run revision changes
- [ ] Create API key in GCP console (or Terraform) for CRM integration
- [ ] Document Gateway URL and API key usage in `README.md`

### Phase 5 Acceptance Checklist

- [ ] `POST /v1/score {"customer_id": "test_123"}` returns valid JSON with all fields (score, band, model_version, top_features, scored_at)
- [ ] Batch endpoint scores 200 customers in < 5 seconds
- [ ] Health endpoint returns current model version
- [ ] Cloud Build pipeline passes all 7 stages on merge to main
- [ ] API Gateway URL is stable and reachable with valid API key
- [ ] Invalid API key returns 401
- [ ] Prediction logs appear in `rv_ml_monitoring.prediction_logs` within 60 seconds of request
- [ ] End-to-end latency (Gateway -> score -> response) < 500ms p95
