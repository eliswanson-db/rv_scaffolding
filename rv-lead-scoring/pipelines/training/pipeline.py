"""KFP pipeline: XGBoost training -> evaluation -> registration -> deployment."""

from kfp import dsl
from kfp.dsl import component, Output, Input, Artifact, Metrics, Model


@component(
    base_image="python:3.11-slim",
    packages_to_install=["google-cloud-bigquery>=3.25.0"],
)
def check_class_balance(
    project_id: str,
    features_dataset: str,
    min_positive_rate: float,
    max_positive_rate: float,
    metrics: Output[Metrics],
) -> dict:
    """Verify label distribution is within acceptable bounds."""
    from google.cloud import bigquery

    client = bigquery.Client(project=project_id)
    query = f"""
        SELECT
            COUNTIF(purchased_90d = 1) AS positive,
            COUNTIF(purchased_90d = 0) AS negative,
            COUNT(*) AS total
        FROM `{features_dataset}.v_training_dataset`
        WHERE split = 'train'
    """
    row = list(client.query(query).result())[0]
    positive_rate = row.positive / row.total

    metrics.log_metric("positive_count", row.positive)
    metrics.log_metric("negative_count", row.negative)
    metrics.log_metric("positive_rate", positive_rate)

    assert positive_rate >= min_positive_rate, (
        f"Positive rate {positive_rate:.3f} below minimum {min_positive_rate}"
    )
    assert positive_rate <= max_positive_rate, (
        f"Positive rate {positive_rate:.3f} above maximum {max_positive_rate}"
    )

    return {
        "positive": row.positive,
        "negative": row.negative,
        "scale_pos_weight": row.negative / row.positive,
    }


@component(
    base_image="python:3.11-slim",
    packages_to_install=[
        "google-cloud-bigquery>=3.25.0",
        "google-cloud-bigquery-storage>=2.25.0",
        "xgboost>=2.1.0",
        "shap>=0.46.0",
        "scikit-learn>=1.5.0",
        "pandas>=2.2.0",
        "pyarrow>=15.0.0",
    ],
)
def train_xgboost(
    project_id: str,
    features_dataset: str,
    class_balance: dict,
    model_artifact: Output[Model],
    shap_artifact: Output[Artifact],
    metrics: Output[Metrics],
):
    """Train XGBoost with SHAP explanations."""
    import json
    import pickle
    from pathlib import Path

    import numpy as np
    import pandas as pd
    import shap
    import xgboost as xgb
    from google.cloud import bigquery
    from sklearn.model_selection import StratifiedKFold
    from sklearn.metrics import roc_auc_score

    client = bigquery.Client(project=project_id)

    feature_cols = [
        "days_since_last_purchase", "purchase_count_3yr", "total_ltv_usd",
        "avg_order_value", "days_since_last_service", "sessions_30d",
        "sessions_60d", "sessions_90d", "vin_pages_viewed_30d",
        "financing_page_views_30d", "avg_time_on_site_seconds",
        "bounce_rate_30d", "household_income_est", "zip_wealth_index",
        "email_click_rate_90d", "lead_form_submissions", "trade_in_inquiries",
    ]

    query = f"""
        SELECT {', '.join(feature_cols)}, purchased_90d
        FROM `{features_dataset}.v_training_dataset`
        WHERE split = 'train'
    """
    df = client.query(query).to_dataframe()
    X = df[feature_cols].values
    y = df["purchased_90d"].values

    params = {
        "objective": "binary:logistic",
        "eval_metric": "auc",
        "max_depth": 6,
        "learning_rate": 0.1,
        "n_estimators": 300,
        "subsample": 0.8,
        "colsample_bytree": 0.8,
        "scale_pos_weight": class_balance["scale_pos_weight"],
        "tree_method": "hist",
        "random_state": 42,
    }

    # 5-fold stratified CV
    skf = StratifiedKFold(n_splits=5, shuffle=True, random_state=42)
    cv_aucs = []
    for train_idx, val_idx in skf.split(X, y):
        model = xgb.XGBClassifier(**params)
        model.fit(X[train_idx], y[train_idx], eval_set=[(X[val_idx], y[val_idx])], verbose=False)
        preds = model.predict_proba(X[val_idx])[:, 1]
        cv_aucs.append(roc_auc_score(y[val_idx], preds))

    metrics.log_metric("cv_auc_mean", float(np.mean(cv_aucs)))
    metrics.log_metric("cv_auc_std", float(np.std(cv_aucs)))

    # Final model on full training set
    final_model = xgb.XGBClassifier(**params)
    final_model.fit(X, y)

    # SHAP values
    explainer = shap.TreeExplainer(final_model)
    shap_values = explainer.shap_values(X[:1000])

    # Save artifacts
    model_path = Path(model_artifact.path)
    model_path.mkdir(parents=True, exist_ok=True)
    final_model.save_model(str(model_path / "model.json"))

    with open(str(model_path / "feature_cols.json"), "w") as f:
        json.dump(feature_cols, f)

    shap_path = Path(shap_artifact.path)
    shap_path.mkdir(parents=True, exist_ok=True)
    with open(str(shap_path / "shap_values.pkl"), "wb") as f:
        pickle.dump({"values": shap_values, "feature_names": feature_cols}, f)

    model_artifact.metadata["framework"] = "xgboost"
    model_artifact.metadata["cv_auc_mean"] = float(np.mean(cv_aucs))


@component(
    base_image="python:3.11-slim",
    packages_to_install=[
        "google-cloud-bigquery>=3.25.0",
        "xgboost>=2.1.0",
        "scikit-learn>=1.5.0",
        "pandas>=2.2.0",
        "pyarrow>=15.0.0",
    ],
)
def evaluate_model(
    project_id: str,
    features_dataset: str,
    model_artifact: Input[Model],
    auc_threshold: float,
    metrics: Output[Metrics],
) -> bool:
    """Evaluate on held-out test set and gate on AUC threshold."""
    import json
    from pathlib import Path

    import xgboost as xgb
    from google.cloud import bigquery
    from sklearn.metrics import roc_auc_score, precision_score, recall_score, f1_score

    model_path = Path(model_artifact.path)
    model = xgb.XGBClassifier()
    model.load_model(str(model_path / "model.json"))

    with open(str(model_path / "feature_cols.json")) as f:
        feature_cols = json.load(f)

    client = bigquery.Client(project=project_id)
    query = f"""
        SELECT {', '.join(feature_cols)}, purchased_90d
        FROM `{features_dataset}.v_training_dataset`
        WHERE split = 'test'
    """
    df = client.query(query).to_dataframe()
    X_test = df[feature_cols].values
    y_test = df["purchased_90d"].values

    probs = model.predict_proba(X_test)[:, 1]
    preds = (probs >= 0.5).astype(int)

    auc = roc_auc_score(y_test, probs)
    precision = precision_score(y_test, preds, zero_division=0)
    recall = recall_score(y_test, preds, zero_division=0)
    f1 = f1_score(y_test, preds, zero_division=0)

    metrics.log_metric("test_auc", auc)
    metrics.log_metric("test_precision", precision)
    metrics.log_metric("test_recall", recall)
    metrics.log_metric("test_f1", f1)

    passed = auc >= auc_threshold
    metrics.log_metric("passed_threshold", int(passed))
    return passed


@component(
    base_image="python:3.11-slim",
    packages_to_install=["google-cloud-aiplatform>=1.70.0"],
)
def register_and_deploy(
    project_id: str,
    region: str,
    endpoint_id: str,
    model_artifact: Input[Model],
    passed_eval: bool,
):
    """Register model in Vertex AI Model Registry and deploy to endpoint."""
    if not passed_eval:
        print("Model did not pass evaluation threshold -- skipping deployment")
        return

    from google.cloud import aiplatform
    from pathlib import Path

    aiplatform.init(project=project_id, location=region)

    model = aiplatform.Model.upload(
        display_name="rv-lead-scoring-xgboost",
        artifact_uri=str(Path(model_artifact.path)),
        serving_container_image_uri="us-docker.pkg.dev/vertex-ai/prediction/xgboost-cpu.2-1:latest",
    )

    endpoint = aiplatform.Endpoint(endpoint_id)
    model.deploy(
        endpoint=endpoint,
        deployed_model_display_name="rv-xgboost-latest",
        machine_type="n1-standard-2",
        min_replica_count=1,
        max_replica_count=3,
        traffic_percentage=0,  # canary: 0% traffic initially
    )


@dsl.pipeline(
    name="rv-model-training",
    description="Train XGBoost, evaluate, register, and deploy to Vertex AI",
)
def training_pipeline(
    project_id: str,
    region: str = "us-central1",
    features_dataset: str = "rv_features",
    endpoint_id: str = "",
    auc_threshold: float = 0.72,
    min_positive_rate: float = 0.01,
    max_positive_rate: float = 0.30,
):
    balance = check_class_balance(
        project_id=project_id,
        features_dataset=features_dataset,
        min_positive_rate=min_positive_rate,
        max_positive_rate=max_positive_rate,
    )

    train = train_xgboost(
        project_id=project_id,
        features_dataset=features_dataset,
        class_balance=balance.output,
    )

    evaluate = evaluate_model(
        project_id=project_id,
        features_dataset=features_dataset,
        model_artifact=train.outputs["model_artifact"],
        auc_threshold=auc_threshold,
    )

    deploy = register_and_deploy(
        project_id=project_id,
        region=region,
        endpoint_id=endpoint_id,
        model_artifact=train.outputs["model_artifact"],
        passed_eval=evaluate.output,
    )


if __name__ == "__main__":
    from kfp import compiler
    compiler.Compiler().compile(training_pipeline, "training_pipeline.yaml")
