# RV Lead Scoring — GCP Architecture Document

**Project:** `rv-lead-scoring`
**Stack:** BigQuery · Vertex AI · Cloud Run · API Gateway · Cloud Build · Pub/Sub · Dataflow
**Audience:** Data Science & Engineering team leads, Claude/Cursor AI agents

***

## System Architecture

The system is a fully GCP-native, MLOps Level 2 pipeline: data flows from source systems through feature engineering into an online scoring API that any internal application can call synchronously.[^1][^2]

```mermaid
flowchart TD
    subgraph Sources["🗄️ Data Sources"]
        SF["Snowflake\n(Transactions, CRM,\nPersona Data)"]
        GA4["GA4 / Website\n(Clickstream Events)"]
        WEB["Live Web Sessions\n(Pub/Sub Events)"]
    end

    subgraph Ingestion["⚙️ Data Ingestion Layer"]
        COMP["Cloud Composer\n(Airflow DAG)\nNightly Incremental Sync"]
        DBT["dbt\nStaging + Identity\nResolution Models"]
        PUBSUB["Pub/Sub\nEvent Stream"]
        DATAFLOW["Dataflow\n(Apache Beam)\nStream Processing"]
    end

    subgraph Warehouse["🏗️ BigQuery — Unified Warehouse"]
        STG["rv_staging\n(transactions,\npersonas,\nidentity_map)"]
        FEAT["rv_features\n(v_customer_features_latest\nfeature snapshots)"]
        TRAIN["Training Views\n(v_training_dataset\nwith labels)"]
        MON["rv_ml_monitoring\n(prediction_logs,\ndrift_scores)"]
    end

    subgraph FeatureStore["⚡ Vertex AI Feature Store"]
        FS_ONLINE["Online Store\n(low-latency reads\nfor inference)"]
        FS_BATCH["Batch Serving\n(for training\npipeline)"]
    end

    subgraph Training["🧠 Model Training — Vertex AI Pipelines"]
        KFP["KFP Pipeline DAG\n1. Build training view\n2. Train XGBoost\n3. Evaluate AUC\n4. Register model"]
        REG["Vertex AI\nModel Registry\n(versioned models)"]
        EXP["Vertex AI\nExperiments\n(SHAP, metrics)"]
    end

    subgraph CICD["🔄 CI/CD — Cloud Build"]
        GH["GitHub Push\n(main branch)"]
        CB["Cloud Build\n1. Tests\n2. Build container\n3. Push to Artifact Registry\n4. Deploy canary\n5. Smoke test\n6. Promote traffic"]
        AR["Artifact Registry\n(serving container\nversions)"]
    end

    subgraph Serving["🚀 Serving Layer"]
        CR["Cloud Run\nFastAPI Inference\nService\n(scales to zero)"]
        AG["API Gateway\n(stable URL,\nAPI key auth)"]
    end

    subgraph Consumers["📱 Internal Consumers"]
        CRM["CRM System"]
        CC["Call Center\nTools"]
        CHAT["Website\nChat / Lead Form"]
        DASH["Looker Studio\nDashboard"]
    end

    subgraph Monitoring["📊 Monitoring & Observability"]
        VMM["Vertex AI\nModel Monitoring\n(feature drift alerts)"]
        LS["Looker Studio\nModel Performance\nDashboard"]
        CM["Cloud Monitoring\nAlerts + PagerDuty"]
    end

    SF -->|"COPY INTO → GCS Parquet"| COMP
    COMP -->|"BQ load"| STG
    STG --> DBT
    DBT -->|"identity resolution"| STG
    GA4 -->|"native BQ export"| FEAT
    WEB --> PUBSUB --> DATAFLOW -->|"session aggregates"| FEAT

    STG --> FEAT
    FEAT -->|"nightly KFP component"| FS_ONLINE
    FEAT --> TRAIN

    TRAIN --> KFP
    KFP --> REG
    KFP --> EXP
    REG -->|"deploy endpoint"| FS_BATCH

    GH --> CB
    CB --> AR
    AR -->|"new image"| CR

    CR -->|"online feature read"| FS_ONLINE
    CR -->|"model prediction"| REG
    CR --> AG

    AG --> CRM
    AG --> CC
    AG --> CHAT
    AG --> DASH

    CR -->|"prediction logs"| MON
    MON --> VMM
    MON --> LS
    VMM --> CM
```

***

## Component Deep Dive

### Data Sources and Ingestion

Snowflake holds transaction history, CRM lead records, and third-party persona data. A nightly **Cloud Composer (Airflow)** DAG runs incremental exports using Snowflake's `COPY INTO @gcs_stage` command, landing Parquet files in GCS, which are then loaded into BigQuery staging tables. The identity resolution model — built in **dbt** — joins these sources via deterministic matching (email hash, phone hash) to produce a `master_entity_id` mapping table that links GA4 client IDs to CRM customer IDs.[^3][^4]

GA4 data lands in BigQuery natively via the standard GA4 BigQuery export (available for GA4 360 or via the free daily export). The raw event table uses a nested `event_params` ARRAY structure that requires `UNNEST` operations in SQL to extract individual parameter values. For real-time session features, website events are published to **Pub/Sub** and processed by a **Dataflow** streaming job (Apache Beam) that aggregates session-level signals within a 30-minute window and writes them to BigQuery.[^5][^6][^7]

### Feature Store Design

**Vertex AI Feature Store** (BigQuery-backed, as of the 2023 redesign) uses BigQuery as the physical storage layer for both batch and online serving. This means the nightly KFP pipeline simply writes a BigQuery table and registers it — the Feature Store online server handles serving sub-100ms feature reads at inference time. The entity type is `customer`, keyed on `master_entity_id`. The 19 registered features span three signal families: web behavior, transaction history, and persona/demographic attributes.[^2][^8][^1]

### Model Training Pipeline

The Kubeflow Pipelines (KFP) training DAG runs on **Vertex AI Pipelines** on a weekly schedule triggered by Cloud Scheduler. It consists of four sequential components: class balance check → XGBoost training (with SHAP explainer) → AUC threshold evaluation → model registration and endpoint deployment. XGBoost is selected as the primary model due to its consistent dominance on tabular classification tasks with mixed numeric/categorical features, class imbalance handling via `scale_pos_weight`, and native SHAP support for explainability. A **BigQuery ML logistic regression** serves as the interpretable baseline and champion comparison model.[^9][^10][^3]

The training view in BigQuery is constructed with strict **point-in-time correctness**: features are computed at snapshot date `T`, and the label (`purchased_90d`) looks forward to `T + 90 days`. The feature window covers the 18 months prior to `T`, ensuring no look-ahead leakage.[^11]

### Serving: Cloud Run + API Gateway

The inference service is a **FastAPI** application containerized and deployed to Cloud Run. At request time, it:[^2]

1. Validates the API key from the request header
2. Calls Vertex AI Feature Store online serving for the `customer_id`'s feature vector (p99 latency ~20ms)
3. Sends the feature vector to the Vertex AI endpoint (XGBoost model) for scoring
4. Enriches the response with SHAP-based top-5 feature explanations
5. Logs the prediction to BigQuery (`rv_ml_monitoring.prediction_logs`)
6. Returns a JSON response with score, band, model version, and top features

Cloud Run's **scale-to-zero** behavior eliminates idle costs, making it cost-effective for internal API usage patterns with non-uniform traffic. A stable URL is maintained via **API Gateway**, which also enforces API key authentication and rate limiting — the Cloud Run revision URL changes on every deployment, but the Gateway URL is permanent.[^3][^2]

### CI/CD Pipeline (Cloud Build)

Every push to `main` triggers a **Cloud Build** pipeline with six stages: unit tests → container build → Artifact Registry push → canary Cloud Run revision (0% traffic) → HTTP smoke test → traffic promotion to 100%. The canary pattern means a broken deployment never receives live traffic — the smoke test must pass before the new revision goes live. Feature pipeline code changes trigger a separate Cloud Build trigger that recompiles and resubmits the KFP pipeline JSON.[^12]

### Monitoring

**Vertex AI Model Monitoring** runs on a daily schedule against the Vertex AI endpoint, comparing the distribution of incoming feature values against the training baseline distribution. Jensen-Shannon divergence > 0.1 on any feature triggers a Cloud Monitoring alert (email + optional PagerDuty). A **Looker Studio dashboard** connected to BigQuery's `rv_ml_monitoring` dataset tracks prediction volume, score band distribution over time, feature drift heatmap, and model accuracy once the 90-day label window closes.[^13][^14][^15]

***

## Repository Structure

```
rv-lead-scoring/
├── README.md                         ← Quickstart, API usage examples
├── cloudbuild.yaml                   ← CI/CD: test → build → deploy → smoke test
├── .github/
│   └── workflows/ci.yml              ← GitHub Actions: PR linting + unit tests
│
├── infra/terraform/
│   ├── modules/
│   │   ├── bigquery/                 ← BQ datasets, tables, IAM
│   │   ├── cloud_run/                ← Cloud Run service + service account + IAM
│   │   ├── vertex_ai/                ← Feature Store, Vertex endpoint, monitoring
│   │   ├── api_gateway/              ← API Gateway + OpenAPI spec
│   │   └── pubsub/                   ← Pub/Sub topics + Dataflow job
│   └── environments/
│       ├── dev/                      ← Dev tfvars (smaller machine types, no HA)
│       └── prod/                     ← Prod tfvars (autoscaling, multi-region)
│
├── pipelines/
│   ├── feature_engineering/
│   │   └── pipeline.py               ← KFP: BQ feature compute → Feature Store ingest
│   ├── training/
│   │   └── pipeline.py               ← KFP: train XGBoost → evaluate → register → deploy
│   └── monitoring/
│       └── drift_check.py            ← Triggered retraining if drift threshold exceeded
│
├── serving/
│   ├── app/
│   │   ├── main.py                   ← FastAPI: /v1/score, /v1/score/batch, /health
│   │   ├── requirements.txt
│   │   └── Dockerfile
│   └── tests/
│       ├── test_api.py               ← Unit tests (mocked Feature Store + endpoint)
│       └── test_integration.py       ← Integration tests (real Cloud Run canary)
│
├── sql/
│   ├── features/
│   │   └── v_customer_features_latest.sql  ← Master feature view (GA4 + transactions + persona)
│   ├── training_views/
│   │   ├── v_training_dataset.sql          ← Labeled training dataset with PIT correctness
│   │   └── bqml_logistic_baseline.sql      ← BQML logistic regression baseline
│   └── monitoring/
│       ├── hourly_prediction_stats.sql
│       └── daily_score_distribution.sql
│
├── dbt/
│   ├── models/staging/
│   │   ├── stg_transactions.sql      ← Snowflake transactions → BQ staging
│   │   └── stg_customer_personas.sql ← Snowflake personas → BQ staging
│   └── models/intermediate/
│       └── int_identity_resolution.sql  ← Deterministic GA4↔CRM matching
│
├── notebooks/
│   ├── 01_feature_validation.ipynb   ← Distribution plots, null rates, correlation
│   └── 02_model_exploration.ipynb    ← ROC curve, SHAP, calibration plot
│
└── docs/
    └── CLAUDE_CURSOR_PLAN.md         ← This build plan for AI-assisted development
```

***

## Request / Response Contract

All internal applications call the API Gateway URL. The contract is stable across model versions — only the `model_version` field in the response changes when a new model is deployed.

### `POST /v1/score`

**Request:**
```json
{
  "customer_id": "cust_12345"
}
```

**Response:**
```json
{
  "customer_id": "cust_12345",
  "propensity_score": 0.82,
  "score_band": "HIGH",
  "model_version": "xgb-v3.1",
  "top_features": [
    { "feature": "vin_pages_viewed_30d",     "shap_value":  0.21 },
    { "feature": "days_since_last_visit",     "shap_value": -0.18 },
    { "feature": "financing_page_views_30d",  "shap_value":  0.15 },
    { "feature": "sessions_90d",              "shap_value":  0.11 },
    { "feature": "total_ltv_usd",             "shap_value":  0.09 }
  ],
  "scored_at": "2026-03-26T23:00:00Z"
}
```

**Score bands:**

| Band | Score Range | Recommended Action |
|------|-------------|-------------------|
| HIGH | ≥ 0.70 | Immediate outreach; priority in CRM queue |
| MEDIUM | 0.40 – 0.69 | Nurture sequence; targeted email campaign |
| LOW | < 0.40 | Suppression or low-cost touchpoint only |

### `POST /v1/score/batch`

Accepts up to 200 `customer_id`s in a single call. Returns an array of score objects in the same format. Useful for overnight CRM scoring jobs.

***

## Key Design Decisions

| Decision | Choice | Rationale |
|---|---|---|
| Serving compute | Cloud Run (not Vertex AI endpoint alone) | Scale-to-zero cost savings; flexibility for pre/post-processing logic[^2] |
| Feature storage | Vertex AI Feature Store (BQ-backed) | Eliminates train/serve skew; sub-100ms online reads[^8] |
| Primary model | XGBoost | Best tabular performance; native SHAP; handles class imbalance[^10] |
| Stable API URL | API Gateway in front of Cloud Run | Cloud Run URLs change per revision; Gateway provides stable, versioned endpoint[^3] |
| CI/CD pattern | Canary → smoke test → promote | Zero-downtime deployments; broken models never receive live traffic[^12] |
| Identity resolution | Deterministic first, probabilistic second | Deterministic = zero false positives; probabilistic extends coverage for unmatched records[^4] |
| Training label window | 90-day forward purchase | Balances signal strength vs. recency; aligns with typical RV sales cycle |
| Retraining cadence | Weekly pipeline, model deploys only if AUC improves | Prevents model churn; champion/challenger framework[^15] |

***

## Phase-by-Phase Build Sequence

The `docs/CLAUDE_CURSOR_PLAN.md` file in the repo contains the complete task list for Claude or Cursor, broken into six executable phases:

| Phase | Deliverable | Duration |
|---|---|---|
| 1 — Infrastructure Bootstrap | Terraform applies; BQ datasets, Feature Store, API Gateway provisioned | Weeks 1–2 |
| 2 — Data Pipeline | Snowflake → BQ sync; dbt staging models; identity resolution | Weeks 3–4 |
| 3 — Feature Engineering | BQ feature view validated; KFP feature pipeline runs; notebooks | Weeks 5–6 |
| 4 — Model Training | XGBoost pipeline end-to-end; AUC > 0.72; SHAP plots | Weeks 7–8 |
| 5 — Serving API | Cloud Run live; Cloud Build green; API Gateway callable | Weeks 9–10 |
| 6 — Monitoring | Drift alerts active; Looker Studio dashboard live | Weeks 11–12 |

Each phase ends with explicit **acceptance criteria** — testable conditions that must pass before the next phase begins. This prevents technical debt accumulation and ensures the system is production-grade from the first deployment.

***

## Getting Started with Claude / Cursor

**Recommended approach:** Open the repo in Cursor (or paste `docs/CLAUDE_CURSOR_PLAN.md` into a Claude project). Work through one phase at a time. For each phase:

1. Read the acceptance criteria first — these define "done"
2. Ask the AI to complete the specific tasks listed, referencing existing files in the repo as context
3. Run the acceptance criteria checks manually before moving to the next phase
4. Commit each passing phase as a tagged release (`git tag phase-1-complete`)

**Example prompt to start Phase 1:**

> "I'm working on the `rv-lead-scoring` GCP project. Please complete Phase 1 from `docs/CLAUDE_CURSOR_PLAN.md`. Start with `infra/terraform/modules/bigquery/main.tf` — create the three BQ datasets and staging tables with the schemas defined in the plan. Then move to `infra/terraform/modules/vertex_ai/main.tf`. Ask me for the `GCP_PROJECT_ID` and `GCP_REGION` values before writing any resource names."

---

## References

1. [Feature Engineering Inside the Model With BigQuery and Vertex AI](https://cloud.google.com/blog/products/data-analytics/feature-engineering-inside-the-model-with-bigquery-and-vertex-ai/) - In this blogpost, we describe how we streamline feature engineering by keeping it close to ML traini...

2. [Serve Features Online from Vertex AI Feature Store for Real-Time ...](https://oneuptime.com/blog/post/2026-02-17-how-to-serve-features-online-from-vertex-ai-feature-store-for-real-time-predictions/view) - Learn how to serve features in real time from Vertex AI Feature Store for low-latency online predict...

3. [End-to-end user journeys for ML models | BigQuery](https://docs.cloud.google.com/bigquery/docs/e2e-journey) - Understand BigQuery ML's end-to-end user journeys for machine learning (ML) models. The workflow cov...

4. [Introduction to Clickstream Data Mining | RudderStack Blog](https://www.rudderstack.com/blog/data-mining-for-clickstream-analytics/) - Learn how to use two key clickstream data mining techniques: Markov Chain and the cSPADE algorithm, ...

5. [How Google BigQuery Complements GA4 for Deeper Data Analysis](https://www.arielsoftwares.com/google-bigquery-ga4-integration/) - Yes, BigQuery allows you to build custom attribution models using SQL or machine learning, offering ...

6. [Session-Level Attribution in GA4 with BigQuery: A Practical Guide](https://www.napkyn.com/blog/session-level-attribution-in-ga4-with-bigquery-a-practical-guide) - This guide from Napkyn explores how to recreate session-level attribution in Google Analytics 4 (GA4...

7. [How to UNNEST GA4 Event Parameters in BigQuery - OWOX BI](https://www.owox.com/blog/articles/unnest-ga4-event-parameters-in-bigquery) - To extract event parameters from GA4 data in BigQuery, you can use the UNNEST function. This functio...

8. [New Vertex AI Feature Store: BigQuery-Powered, GenAI-Ready](https://cloud.google.com/blog/products/ai-machine-learning/new-vertex-ai-feature-store-bigquery-powered-genai-ready) - Feature Store is now fully powered by your organization's existing BigQuery infrastructure and unloc...

9. [How BigQuery ML does feature preprocessing | Google Cloud Blog](https://cloud.google.com/blog/products/data-analytics/how-bigquery-ml-does-feature-preprocessing/) - With modular preprocessing, you can create transformation only models that can also be reused in oth...

10. [Shopper intent prediction from clickstream e-commerce data with ...](https://www.nature.com/articles/s41598-020-73622-y) - We address the problem of user intent prediction from clickstream data of an e-commerce website via ...

11. [Data-driven prediction of future purchase behavior in cross-border e ...](https://journals.plos.org/plosone/article?id=10.1371%2Fjournal.pone.0337932) - Temporal modeling: Use LSTM/Transformer to capture long-range dependencies in denoised sequences. St...

12. [Predict Visitor Purchases with a Classification Model with BigQuery ML](https://github.com/IamVigneshC/GCP-BigQueryML-ClassificationModel) - Create a Machine Learning model in BigQuery to predict whether or not a new user is likely to purcha...

13. [How to Build a Model Performance Dashboard with Vertex AI and ...](https://oneuptime.com/blog/post/2026-02-17-how-to-build-a-model-performance-dashboard-with-vertex-ai-and-bigquery/view) - Learn how to build a comprehensive model performance dashboard using Vertex AI metrics and BigQuery ...

14. [What Looker Vertex AI Actually Does and When to Use It - hoop.dev](https://hoop.dev/blog/what-looker-vertex-ai-actually-does-and-when-to-use-it/) - Vertex AI hosts your trained models through endpoints. The integration connects these worlds so that...

15. [Introduction to Vertex AI Model Monitoring](https://docs.cloud.google.com/vertex-ai/docs/model-monitoring/overview) - Vertex AI Model Monitoring lets you run monitoring jobs as needed or on a regular schedule to track ...

