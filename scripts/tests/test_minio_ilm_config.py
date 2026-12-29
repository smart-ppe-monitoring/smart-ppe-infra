import json
import re
from pathlib import Path
import yaml

INFRA_ROOT = Path(__file__).resolve().parents[2]


def _extract_heredoc_json(script_text: str, filename: str) -> dict:
    pattern = rf"cat > /tmp/{re.escape(filename)} <<EOF\n(.*?)\nEOF"
    match = re.search(pattern, script_text, flags=re.DOTALL)
    assert match is not None, f"Missing heredoc for {filename} in init-minio-buckets.sh"
    raw = match.group(1)
    raw = raw.replace("${EVIDENCE_RETENTION_DAYS}", "90")
    raw = raw.replace("${DATASET_EXPORT_RETENTION_DAYS}", "180")
    return json.loads(raw)


def test_init_minio_buckets_script_is_posix_lf_and_safe():
    script_path = INFRA_ROOT / "scripts" / "init-minio-buckets.sh"
    raw_bytes = script_path.read_bytes()
    assert b"\r\n" not in raw_bytes, "init-minio-buckets.sh MUST use LF line endings (no CRLF)"
    text = raw_bytes.decode("utf-8")

    assert text.startswith("#!/bin/sh\n"), "init-minio-buckets.sh must start with #!/bin/sh"
    for bashism in ("[[", "BASH_SOURCE", "pipefail", "declare "):
        assert bashism not in text, f"Found non-POSIX bashism {bashism!r} in init-minio-buckets.sh"

    assert 'mc mb --ignore-existing "local/${bucket}"' in text
    assert 'mc anonymous set none "local/${BUCKET_EVIDENCES}"' in text
    assert 'mc anonymous set none "local/${BUCKET_EVIDENCES}/camera-videos"' in text
    assert 'mc anonymous set none "local/${BUCKET_MODELS}"' in text
    assert 'mc anonymous set none "local/${BUCKET_DATASETS}"' in text
    assert 'mc version enable "local/${BUCKET_MODELS}"' in text
    assert 'mc version enable "local/${BUCKET_DATASETS}"' in text
    assert 'mc ilm rule import "local/${BUCKET_EVIDENCES}"' in text
    assert 'mc ilm rule import "local/${BUCKET_DATASETS}"' in text
    assert 'mc ilm rule import "local/${BUCKET_MODELS}"' in text

    evidences_ilm = _extract_heredoc_json(text, "ilm-evidences.json")
    ev_rules = {r["ID"]: r for r in evidences_ilm["Rules"]}
    assert ev_rules["evidences-raw-retention"]["Filter"]["Prefix"] == "evidences/"
    assert ev_rules["evidences-raw-retention"]["Expiration"]["Days"] == 90
    assert ev_rules["tmp-unconfirmed-cleanup"]["Filter"]["Prefix"] == "tmp/"
    assert ev_rules["tmp-unconfirmed-cleanup"]["Expiration"]["Days"] == 7
    assert "AbortIncompleteMultipartUpload" not in text
    assert "api.stale_uploads_expiry" in text
    for rule in evidences_ilm["Rules"]:
        if "Expiration" in rule:
            prefix = rule["Filter"]["Prefix"]
            assert not prefix.startswith("camera-videos")
            assert not prefix.startswith("avatars")
            assert prefix != ""

    datasets_ilm = _extract_heredoc_json(text, "ilm-datasets.json")
    ds_rules = {r["ID"]: r for r in datasets_ilm["Rules"]}
    assert ds_rules["datasets-exports-retention"]["Filter"]["Prefix"] == "datasets/exports/"
    assert ds_rules["datasets-exports-retention"]["Expiration"]["Days"] == 180
    assert ds_rules["datasets-staging-cleanup"]["Filter"]["Prefix"] == "datasets/staging/"
    assert ds_rules["datasets-staging-cleanup"]["Expiration"]["Days"] == 30
    for rule in datasets_ilm["Rules"]:
        if "Expiration" in rule:
            prefix = rule["Filter"]["Prefix"]
            assert not prefix.startswith("datasets/curated")
            assert not prefix.startswith("datasets/manifests")
            assert prefix != ""

    models_ilm = _extract_heredoc_json(text, "ilm-models.json")
    mdl_rules = {r["ID"]: r for r in models_ilm["Rules"]}
    assert mdl_rules["models-staging-cleanup"]["Filter"]["Prefix"] == "models/staging/"
    assert mdl_rules["models-staging-cleanup"]["Expiration"]["Days"] == 30
    assert mdl_rules["models-noncurrent-cleanup"]["Filter"]["Prefix"] == "models/"
    assert mdl_rules["models-noncurrent-cleanup"]["NoncurrentVersionExpiration"]["NoncurrentDays"] == 180
    assert "Expiration" not in mdl_rules["models-noncurrent-cleanup"]
    for rule in models_ilm["Rules"]:
        if "Expiration" in rule:
            prefix = rule["Filter"]["Prefix"]
            assert prefix == "models/staging/"
            assert not prefix.startswith("models/active")
            assert not prefix.startswith("models/deployed")
            assert prefix != ""


def test_compose_files_configure_minio_init_and_phase4_env():
    for fname in ("docker-compose.yml", "docker-compose.infra.yml", "docker-compose.prod.yml"):
        data = yaml.safe_load((INFRA_ROOT / fname).read_text(encoding="utf-8"))
        minio_init = data["services"]["minio-init"]
        assert minio_init["entrypoint"] == ["/bin/sh", "/scripts/init-minio-buckets.sh"], fname
        assert "./scripts/init-minio-buckets.sh:/scripts/init-minio-buckets.sh:ro" in minio_init["volumes"], fname
        env = minio_init["environment"]
        assert env["HOME"] == "/tmp", fname
        assert "PPE_MINIO_BUCKET_MODELS" in env, fname
        assert "PPE_MINIO_BUCKET_DATASETS" in env, fname
        assert "PPE_EVIDENCE_RETENTION_DAYS" in env, fname
        assert "PPE_DATASET_EXPORT_RETENTION_DAYS" in env, fname

    for fname in ("docker-compose.yml", "docker-compose.prod.yml"):
        data = yaml.safe_load((INFRA_ROOT / fname).read_text(encoding="utf-8"))
        media_env = "\n".join(data["services"]["media-service"]["environment"])
        for expected in (
            "PPE_MINIO_BUCKET_MODELS=",
            "PPE_MINIO_BUCKET_DATASETS=",
            "PPE_EVIDENCE_RETENTION_DAYS=",
            "PPE_DATASET_EXPORT_RETENTION_DAYS=",
            "MEDIA_MODEL_MAX_UPLOAD_MB=",
            "MEDIA_DATASET_MAX_UPLOAD_MB=",
            "REPORTING_SERVICE_URL=http://reporting-service:8894",
        ):
            assert expected in media_env, f"{expected} missing in {fname} media-service"

        ai_env = "\n".join(data["services"]["ai-service"]["environment"])
        for expected in (
            "PPE_MINIO_BUCKET_MODELS=",
            "PPE_MINIO_BUCKET_DATASETS=",
            "AI_SHARDING_MODE=",
            "AI_WORKER_ID=",
            "AI_WORKER_TOTAL=",
            "AI_MODEL_CACHE_MAX_MODELS=",
            "AI_INFER_QUEUE_MAX_SIZE=",
        ):
            assert expected in ai_env, f"{expected} missing in {fname} ai-service"


def test_traefik_routes_all_three_minio_buckets_and_env_examples_updated():
    for rel in (
        "traefik/dynamic.yml",
        "traefik/dynamic.prod.yml.tmpl",
        "traefik/generated/dynamic.yml",
    ):
        cfg = yaml.safe_load((INFRA_ROOT / rel).read_text(encoding="utf-8"))
        rule = cfg["http"]["routers"]["minio-evidences"]["rule"]
        assert "/ppe-evidences" in rule, rel
        assert "/ppe-models" in rule, rel
        assert "/ppe-datasets" in rule, rel
        assert "/minio/health/live" in rule, rel

    gen_text = (INFRA_ROOT / "traefik" / "generated" / "dynamic.yml").read_text(encoding="utf-8")
    assert "__GATEWAY_INTERNAL_SECRET__" not in gen_text

    for env_file in (".env.example", ".env.prod.example"):
        env_text = (INFRA_ROOT / env_file).read_text(encoding="utf-8")
        for key in (
            "PPE_MINIO_BUCKET_MODELS=ppe-models",
            "PPE_MINIO_BUCKET_DATASETS=ppe-datasets",
            "PPE_EVIDENCE_RETENTION_DAYS=90",
            "PPE_DATASET_EXPORT_RETENTION_DAYS=180",
            "MEDIA_MODEL_MAX_UPLOAD_MB=500",
            "MEDIA_DATASET_MAX_UPLOAD_MB=500",
            "AI_SHARDING_MODE=auto",
            "AI_WORKER_TOTAL=1",
            "AI_MODEL_CACHE_MAX_MODELS=8",
            "AI_INFER_QUEUE_MAX_SIZE=64",
        ):
            assert key in env_text, f"{key} missing in {env_file}"

    for script_name in ("scripts/deploy-vm.sh", "scripts/deploy-service.sh"):
        script_text = (INFRA_ROOT / script_name).read_text(encoding="utf-8")
        assert "init-minio-buckets.sh" in script_text, script_name
