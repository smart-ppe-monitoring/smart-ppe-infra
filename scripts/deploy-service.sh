#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# Smart PPE Monitoring — Single-Service & Infra Production CD Deploy Script
# Usage:
#   bash scripts/deploy-service.sh <target>
# Targets:
#   identity-service | site-service | camera-service | incident-service |
#   media-service | reporting-service | notification-service | ai-service |
#   infra | all
# =============================================================================

TARGET="${1:-}"

log() {
  echo "[deploy-service] $*"
}

die() {
  echo "[deploy-service] ERROR: $*" >&2
  exit 1
}

case "${TARGET}" in
  identity-service|site-service|camera-service|incident-service|media-service|reporting-service|notification-service|ai-service|infra|all)
    ;;
  *)
    die "Invalid target '${TARGET}'. Expected one of: identity-service, site-service, camera-service, incident-service, media-service, reporting-service, notification-service, ai-service, infra, all"
    ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
WORKSPACE_DIR="$(cd "${INFRA_DIR}/.." && pwd)"

ENV_FILE="${INFRA_DIR}/.env.prod"
COMPOSE_FILE="${INFRA_DIR}/docker-compose.prod.yml"
GIT_BRANCH="${GIT_BRANCH:-main}"
LOCK_FILE="/tmp/smart-ppe-deploy.lock"

exec 200>"${LOCK_FILE}"
log "Waiting for deploy lock (${LOCK_FILE})..."
flock -w 900 200 || die "Timed out waiting for deploy lock (${LOCK_FILE})"
log "Acquired deploy lock for target '${TARGET}'."

[[ -f "${ENV_FILE}" ]] || die "Missing ${ENV_FILE}. Run scripts/deploy-vm.sh first to bootstrap the VM."
[[ -f "${COMPOSE_FILE}" ]] || die "Missing ${COMPOSE_FILE}"

set -a
# shellcheck disable=SC1090
source "${ENV_FILE}"
set +a

if [[ -z "${GRAFANA_ADMIN_PASSWORD:-}" ]]; then
  GRAFANA_ADMIN_PASSWORD="$(openssl rand -hex 16)"
  {
    echo ""
    echo "# Auto-generated Grafana admin credentials"
    grep -q '^GRAFANA_ADMIN_USER=' "${ENV_FILE}" || echo "GRAFANA_ADMIN_USER=admin"
    echo "GRAFANA_ADMIN_PASSWORD=${GRAFANA_ADMIN_PASSWORD}"
  } >> "${ENV_FILE}"
  export GRAFANA_ADMIN_USER="${GRAFANA_ADMIN_USER:-admin}"
  export GRAFANA_ADMIN_PASSWORD
  log "Auto-generated missing GRAFANA_ADMIN_PASSWORD in ${ENV_FILE}."
fi

[[ -n "${API_DOMAIN:-}" ]] || die "API_DOMAIN is required in .env.prod"
[[ -n "${FRONTEND_URL:-}" ]] || die "FRONTEND_URL is required in .env.prod"
[[ ${#GATEWAY_INTERNAL_SECRET} -ge 32 ]] || die "GATEWAY_INTERNAL_SECRET must be >= 32 chars in .env.prod"

if [[ -n "${TRUSTED_PROXY_IPS:-}" ]] && [[ -z "${TRUST_PROXY:-}" || "${TRUST_PROXY:-}" == "1" || "${TRUST_PROXY:-}" == "true" ]]; then
  export TRUST_PROXY="loopback,linklocal,uniquelocal"
fi

if [[ -z "${LETSENCRYPT_EMAIL:-}" ]] || [[ "${LETSENCRYPT_EMAIL}" == *"example.com"* ]] || [[ "${LETSENCRYPT_EMAIL}" == *"your-real-email"* ]]; then
  die "Set a real LETSENCRYPT_EMAIL in ${ENV_FILE} before deploying."
fi

if grep -q "CHANGE_ME_AUTO_GENERATED" "${ENV_FILE}"; then
  die "Found unreplaced CHANGE_ME_AUTO_GENERATED in ${ENV_FILE}."
fi

dcli() {
  if docker info >/dev/null 2>&1; then
    docker "$@"
  else
    sudo docker "$@"
  fi
}

dc() {
  dcli compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" "$@"
}

pull_repo() {
  local repo_dir="$1"
  [[ -d "${repo_dir}/.git" ]] || die "Repository not found: ${repo_dir}"
  log "Pulling $(basename "${repo_dir}") (${GIT_BRANCH})..."
  git -C "${repo_dir}" fetch origin "${GIT_BRANCH}:refs/remotes/origin/${GIT_BRANCH}"
  git -C "${repo_dir}" checkout -B "${GIT_BRANCH}" "origin/${GIT_BRANCH}"
}

ensure_satellite_pubkey() {
  local short_svc="$1"
  local src_pub="${WORKSPACE_DIR}/smart-ppe-identity-service/keys/public.key.pem"
  local dst_dir="${WORKSPACE_DIR}/smart-ppe-${short_svc}-service/keys"
  local dst_pub="${dst_dir}/public.key.pem"
  [[ -f "${src_pub}" ]] || die "Missing Identity public key at ${src_pub}. Run scripts/deploy-vm.sh first."
  mkdir -p "${dst_dir}"
  if [[ ! -f "${dst_pub}" ]] || ! cmp -s "${src_pub}" "${dst_pub}"; then
    cp "${src_pub}" "${dst_pub}"
    chmod 644 "${dst_pub}"
    log "Synced public.key.pem -> smart-ppe-${short_svc}-service/keys/"
  fi
}

wait_healthy() {
  local container="$1"
  local timeout_s="${2:-120}"
  local elapsed=0
  local status=""

  log "Waiting for '${container}' to become healthy (timeout: ${timeout_s}s)..."
  while [[ ${elapsed} -lt ${timeout_s} ]]; do
    status="$(dcli inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "${container}" 2>/dev/null || echo "missing")"
    if [[ "${status}" == "healthy" || "${status}" == "running" ]]; then
      log "'${container}' is ${status} (${elapsed}s)."
      return 0
    fi
    if [[ "${status}" == "unhealthy" ]]; then
      echo "[deploy-service] Recent logs from unhealthy '${container}':" >&2
      dcli logs --tail 60 "${container}" >&2 || true
      die "Container '${container}' became unhealthy."
    fi
    sleep 3
    elapsed=$((elapsed + 3))
  done

  echo "[deploy-service] Recent logs from '${container}' after timeout:" >&2
  dcli logs --tail 60 "${container}" >&2 || true
  die "Timed out waiting for '${container}' (last status: ${status})."
}

cleanup_disk() {
  dcli image prune -f >/dev/null 2>&1 || true
  local used_pct=""
  used_pct="$(df --output=pcent / | tail -n 1 | tr -dc '0-9' || true)"
  if [[ -n "${used_pct}" && "${used_pct}" -ge 80 ]]; then
    log "Disk usage at ${used_pct}% (>= 80%); pruning stale Docker build cache (>7d)..."
    dcli builder prune -f --filter "until=168h" >/dev/null 2>&1 || true
  fi
  df -h /
}

render_traefik_prod() {
  local gen_dir="${INFRA_DIR}/traefik/generated"
  mkdir -p "${gen_dir}"

  (umask 077 && python3 - "${INFRA_DIR}/traefik/traefik.prod.yml.tmpl" "${gen_dir}/traefik.prod.yml" \
    "${INFRA_DIR}/traefik/dynamic.prod.yml.tmpl" "${gen_dir}/dynamic.prod.yml" <<'PYEOF'
import ipaddress
import os
import sys

t_src, t_dst, d_src, d_dst = sys.argv[1:5]

raw_trusted = [
    item.strip()
    for item in os.environ.get("TRUSTED_PROXY_IPS", "").split(",")
    if item.strip()
]
validated_cidrs = []
for entry in raw_trusted:
    try:
        net = ipaddress.ip_network(entry, strict=False)
    except ValueError as exc:
        print(f"[deploy-service] ERROR: Invalid IP/CIDR in TRUSTED_PROXY_IPS: {entry!r} ({exc})", file=sys.stderr)
        sys.exit(1)
    validated_cidrs.append(str(net))

replacements = {
    "__LETSENCRYPT_EMAIL__": os.environ["LETSENCRYPT_EMAIL"],
    "__API_DOMAIN__": os.environ["API_DOMAIN"],
    "__FRONTEND_URL__": os.environ["FRONTEND_URL"],
    "__GATEWAY_INTERNAL_SECRET__": os.environ["GATEWAY_INTERNAL_SECRET"],
}

for src, dst in ((t_src, t_dst), (d_src, d_dst)):
    with open(src, "r", encoding="utf-8") as f:
        content = f.read()
    for k, v in replacements.items():
        content = content.replace(k, v)
    if src == t_src:
        extra_trusted = "\n".join(f'        - "{cidr}"' for cidr in validated_cidrs)
        content = content.replace("        # __TRUSTED_PROXY_IPS_YAML__", extra_trusted if extra_trusted else "")
    if src == d_src:
        if validated_cidrs:
            excluded_lines = ['            excludedIPs:', '              - "127.0.0.1/32"', '              - "::1/128"']
            excluded_lines.extend(f'              - "{cidr}"' for cidr in validated_cidrs)
            content = content.replace("            # __RATELIMIT_IP_STRATEGY__\n            depth: 0", "\n".join(excluded_lines))
        else:
            content = content.replace("            # __RATELIMIT_IP_STRATEGY__\n", "")
    with open(dst, "w", encoding="utf-8", newline="\n") as f:
        f.write(content)
PYEOF
  )

  chmod 600 "${gen_dir}/dynamic.prod.yml"
  chmod 644 "${gen_dir}/traefik.prod.yml"
  log "Rendered production Traefik configs in ${gen_dir}."
}

case "${TARGET}" in
  identity-service|site-service|camera-service|incident-service|media-service|reporting-service|notification-service)
    SHORT_SVC="${TARGET%-service}"
    CONTAINER_NAME="${SHORT_SVC}_service"
    REPO_DIR="${WORKSPACE_DIR}/smart-ppe-${TARGET}"

    pull_repo "${REPO_DIR}"
    if [[ "${TARGET}" != "identity-service" ]]; then
      ensure_satellite_pubkey "${SHORT_SVC}"
    fi

    log "Building ${TARGET}..."
    dc build "${TARGET}"

    log "Running Prisma migrations for ${TARGET}..."
    dc run --rm -T --no-deps "${TARGET}" ./node_modules/.bin/prisma migrate deploy </dev/null

    log "Updating container ${CONTAINER_NAME}..."
    dc up -d --no-deps "${TARGET}"
    wait_healthy "${CONTAINER_NAME}" 120

    if [[ "${TARGET}" == "reporting-service" ]]; then
      log "Seeding reporting-service defaults (idempotent)..."
      dc exec -T reporting-service ./node_modules/.bin/tsx prisma/seed.ts </dev/null
    fi

    cleanup_disk
    log "Verifying public HTTPS gateway health..."
    curl -fsS --max-time 15 "https://${API_DOMAIN}/api/v1/health" >/dev/null
    log "Deployed ${TARGET} successfully."
    ;;

  ai-service)
    REPO_DIR="${WORKSPACE_DIR}/smart-ppe-ai-service"
    pull_repo "${REPO_DIR}"

    if [[ ! -f "${REPO_DIR}/models/yolo11s_joint_phase3.pt" ]]; then
      log "WARNING: ${REPO_DIR}/models/yolo11s_joint_phase3.pt not found (using configured YOLO_MODEL_PATH=${YOLO_MODEL_PATH:-unset})."
    fi

    log "Building ai-service..."
    dc build ai-service

    log "Updating container ai_service..."
    dc up -d --no-deps ai-service
    wait_healthy "ai_service" 150

    log "AI Service /health payload:"
    dcli exec ai_service python -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=5).read().decode())"

    cleanup_disk
    log "Deployed ai-service successfully."
    ;;

  infra)
    pull_repo "${INFRA_DIR}"
    render_traefik_prod

    log "Ensuring uuid_generate_v7() on all 7 databases..."
    dc exec -T ppe-postgres psql -v ON_ERROR_STOP=1 -U "${PPE_POSTGRES_USER:-postgres}" < "${SCRIPT_DIR}/init-uuidv7.sql" >/dev/null

    BUCKET_EVIDENCES="${PPE_MINIO_BUCKET_EVIDENCES:-ppe-evidences}"
    BUCKET_MODELS="${PPE_MINIO_BUCKET_MODELS:-ppe-models}"
    BUCKET_DATASETS="${PPE_MINIO_BUCKET_DATASETS:-ppe-datasets}"
    log "Enforcing strict private MinIO bucket policies and ILM on '${BUCKET_EVIDENCES}', '${BUCKET_MODELS}', '${BUCKET_DATASETS}'..."
    MINIO_READY=false
    for _ in $(seq 1 15); do
      if dc exec -T ppe-minio mc alias set local http://127.0.0.1:9000 "${PPE_MINIO_ROOT_USER}" "${PPE_MINIO_ROOT_PASSWORD}" </dev/null >/dev/null 2>&1; then
        dc exec -T \
          -e HOME=/tmp \
          -e MINIO_ENDPOINT=http://127.0.0.1:9000 \
          -e MINIO_ROOT_USER="${PPE_MINIO_ROOT_USER}" \
          -e MINIO_ROOT_PASSWORD="${PPE_MINIO_ROOT_PASSWORD}" \
          -e PPE_MINIO_BUCKET_EVIDENCES="${BUCKET_EVIDENCES}" \
          -e PPE_MINIO_BUCKET_MODELS="${BUCKET_MODELS}" \
          -e PPE_MINIO_BUCKET_DATASETS="${BUCKET_DATASETS}" \
          -e PPE_EVIDENCE_RETENTION_DAYS="${PPE_EVIDENCE_RETENTION_DAYS:-90}" \
          -e PPE_DATASET_EXPORT_RETENTION_DAYS="${PPE_DATASET_EXPORT_RETENTION_DAYS:-180}" \
          ppe-minio /bin/sh -s < "${SCRIPT_DIR}/init-minio-buckets.sh" || die "Failed to initialize MinIO private buckets and ILM policies"
        MINIO_READY=true
        break
      fi
      sleep 2
    done
    [[ "${MINIO_READY}" == "true" ]] || die "MinIO did not become ready in time."

    log "Applying compose stack updates and restarting traefik..."
    dc up -d --no-build --remove-orphans
    dc restart traefik
    wait_healthy "app_gateway" 60

    cleanup_disk
    log "Verifying public HTTPS endpoints..."
    curl -fsS --max-time 15 "https://${API_DOMAIN}/api/v1/health" >/dev/null
    curl -fsS --max-time 15 "https://${API_DOMAIN}/minio/health/live" >/dev/null
    log "Deployed infra successfully."
    ;;

  all)
    pull_repo "${INFRA_DIR}"
    log "Running full workspace deploy via scripts/deploy-vm.sh..."
    bash "${SCRIPT_DIR}/deploy-vm.sh"
    cleanup_disk
    log "Deployed full stack successfully."
    ;;
esac
