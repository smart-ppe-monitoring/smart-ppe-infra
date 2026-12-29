#!/bin/sh
set -eu

# =============================================================================
# Idempotent MinIO Bucket, Privacy, Versioning & ILM Lifecycle Initialization
# POSIX /bin/sh (LF) for cgr.dev/chainguard/minio non-root containers
# =============================================================================

export HOME="${HOME:-/tmp}"

MINIO_ENDPOINT="${MINIO_ENDPOINT:-http://ppe-minio:9000}"
MINIO_ROOT_USER="${MINIO_ROOT_USER:-minio_admin}"
MINIO_ROOT_PASSWORD="${MINIO_ROOT_PASSWORD:-minio_admin_secret}"

BUCKET_EVIDENCES="${PPE_MINIO_BUCKET_EVIDENCES:-${BUCKET_NAME:-ppe-evidences}}"
BUCKET_MODELS="${PPE_MINIO_BUCKET_MODELS:-ppe-models}"
BUCKET_DATASETS="${PPE_MINIO_BUCKET_DATASETS:-ppe-datasets}"

EVIDENCE_RETENTION_DAYS="${PPE_EVIDENCE_RETENTION_DAYS:-90}"
DATASET_EXPORT_RETENTION_DAYS="${PPE_DATASET_EXPORT_RETENTION_DAYS:-180}"

cleanup_tmp() {
  rm -f /tmp/ilm-evidences.json /tmp/ilm-datasets.json /tmp/ilm-models.json
}
trap cleanup_tmp EXIT

echo "[minio-init] Configuring mc alias against ${MINIO_ENDPOINT}..."
mc alias set local "${MINIO_ENDPOINT}" "${MINIO_ROOT_USER}" "${MINIO_ROOT_PASSWORD}"

# 1. Idempotent private bucket creation
for bucket in "${BUCKET_EVIDENCES}" "${BUCKET_MODELS}" "${BUCKET_DATASETS}"; do
  mc mb --ignore-existing "local/${bucket}"
done

# 2. Enforce strict private access (zero anonymous public read) - MUST NOT be skipped
mc anonymous set none "local/${BUCKET_EVIDENCES}"
mc anonymous set none "local/${BUCKET_EVIDENCES}/camera-videos"
mc anonymous set none "local/${BUCKET_MODELS}"
mc anonymous set none "local/${BUCKET_DATASETS}"

# 3. Enable versioning on models & datasets (graceful if backend unsupported)
mc version enable "local/${BUCKET_MODELS}" >/dev/null 2>&1 || \
  echo "[minio-init] WARN: versioning not enabled on ${BUCKET_MODELS}; continuing."
mc version enable "local/${BUCKET_DATASETS}" >/dev/null 2>&1 || \
  echo "[minio-init] WARN: versioning not enabled on ${BUCKET_DATASETS}; continuing."

# 4. Idempotent ILM Lifecycle Policies
# NEVER auto-expire: models/active/, models/deployed/, datasets/curated/, datasets/manifests/, camera-videos/, avatars/
# Note: MinIO natively cleans up incomplete multipart uploads server-wide via api.stale_uploads_expiry
# and rejects AbortIncompleteMultipartUpload in bucket lifecycle XML on cgr.dev/chainguard/minio:latest.

cat > /tmp/ilm-evidences.json <<EOF
{
  "Rules": [
    {
      "ID": "evidences-raw-retention",
      "Status": "Enabled",
      "Filter": { "Prefix": "evidences/" },
      "Expiration": { "Days": ${EVIDENCE_RETENTION_DAYS} }
    },
    {
      "ID": "tmp-unconfirmed-cleanup",
      "Status": "Enabled",
      "Filter": { "Prefix": "tmp/" },
      "Expiration": { "Days": 7 }
    }
  ]
}
EOF

cat > /tmp/ilm-datasets.json <<EOF
{
  "Rules": [
    {
      "ID": "datasets-exports-retention",
      "Status": "Enabled",
      "Filter": { "Prefix": "datasets/exports/" },
      "Expiration": { "Days": ${DATASET_EXPORT_RETENTION_DAYS} }
    },
    {
      "ID": "datasets-staging-cleanup",
      "Status": "Enabled",
      "Filter": { "Prefix": "datasets/staging/" },
      "Expiration": { "Days": 30 }
    }
  ]
}
EOF

cat > /tmp/ilm-models.json <<EOF
{
  "Rules": [
    {
      "ID": "models-staging-cleanup",
      "Status": "Enabled",
      "Filter": { "Prefix": "models/staging/" },
      "Expiration": { "Days": 30 }
    },
    {
      "ID": "models-noncurrent-cleanup",
      "Status": "Enabled",
      "Filter": { "Prefix": "models/" },
      "NoncurrentVersionExpiration": { "NoncurrentDays": 180 }
    }
  ]
}
EOF

mc ilm rule import "local/${BUCKET_EVIDENCES}" < /tmp/ilm-evidences.json
mc ilm rule import "local/${BUCKET_DATASETS}" < /tmp/ilm-datasets.json
mc ilm rule import "local/${BUCKET_MODELS}" < /tmp/ilm-models.json

echo "[minio-init] Private buckets and ILM policies verified for: ${BUCKET_EVIDENCES}, ${BUCKET_MODELS}, ${BUCKET_DATASETS}"
