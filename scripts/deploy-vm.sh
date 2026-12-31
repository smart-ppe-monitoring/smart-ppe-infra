#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# Smart PPE Monitoring — Azure Ubuntu VM Production Bootstrap & Deploy Script
# Usage:
#   bash scripts/deploy-vm.sh [--skip-pull]
# =============================================================================

SKIP_PULL=false
if [[ "${1:-}" == "--skip-pull" ]]; then
  SKIP_PULL=true
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
WORKSPACE_DIR="$(cd "${INFRA_DIR}/.." && pwd)"

ENV_EXAMPLE="${INFRA_DIR}/.env.prod.example"
ENV_FILE="${INFRA_DIR}/.env.prod"
COMPOSE_FILE="${INFRA_DIR}/docker-compose.prod.yml"
GIT_ORG="https://github.com/smart-ppe-monitoring"
GIT_BRANCH="${GIT_BRANCH:-main}"

SIBLING_REPOS=(
  "smart-ppe-identity-service"
  "smart-ppe-site-service"
  "smart-ppe-camera-service"
  "smart-ppe-incident-service"
  "smart-ppe-media-service"
  "smart-ppe-reporting-service"
  "smart-ppe-notification-service"
  "smart-ppe-ai-service"
  "smart-ppe-shared-contracts"
)

SATELLITE_SERVICES=(
  "site"
  "camera"
  "incident"
  "media"
  "reporting"
  "notification"
)

log() {
  echo "[deploy-vm] $*"
}

die() {
  echo "[deploy-vm] ERROR: $*" >&2
  exit 1
}

# Wrapper for docker compose so it works both before and after group re-login
dc() {
  if docker info >/dev/null 2>&1; then
    docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" "$@"
  else
    sudo docker compose --env-file "${ENV_FILE}" -f "${COMPOSE_FILE}" "$@"
  fi
}

# ── 1. Install Docker Engine + Compose Plugin on Ubuntu if missing ────────────
if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  log "Installing Docker Engine and Docker Compose plugin..."
  sudo apt-get update -y
  sudo apt-get install -y ca-certificates curl gnupg openssl python3 git
  sudo install -m 0755 -d /etc/apt/keyrings
  if [[ ! -f /etc/apt/keyrings/docker.asc ]]; then
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo tee /etc/apt/keyrings/docker.asc >/dev/null
    sudo chmod a+r /etc/apt/keyrings/docker.asc
  fi
  ARCH="$(dpkg --print-architecture)"
  CODENAME="$(. /etc/os-release && echo "${VERSION_CODENAME}")"
  echo \
    "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${CODENAME} stable" | \
    sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
  sudo apt-get update -y
  sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  sudo systemctl enable --now docker
  if id -nG "${USER}" | grep -qwv docker; then
    sudo usermod -aG docker "${USER}" || true
  fi
else
  # Ensure openssl & python3 exist
  if ! command -v openssl >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
    sudo apt-get update -y
    sudo apt-get install -y openssl python3 git
  fi
fi

# ── 2. Ensure 4 GB Swap exists to prevent OOM on YOLO / builds ───────────────
if [[ "$(free -m | awk '/^Swap:/ {print $2}')" -eq 0 ]]; then
  log "Creating 4 GB swapfile at /swapfile..."
  sudo fallocate -l 4G /swapfile || sudo dd if=/dev/zero of=/swapfile bs=1M count=4096 status=progress
  sudo chmod 600 /swapfile
  sudo mkswap /swapfile
  sudo swapon /swapfile
  if ! grep -q '^/swapfile ' /etc/fstab; then
    echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
  fi
else
  log "Swap already configured."
fi

# ── 3. Clone or pull all 9 sibling repositories ──────────────────────────────
if [[ "${SKIP_PULL}" == "false" ]]; then
  log "Syncing sibling repositories (branch: ${GIT_BRANCH})..."
  for repo in "${SIBLING_REPOS[@]}"; do
    target="${WORKSPACE_DIR}/${repo}"
    if [[ -d "${target}/.git" ]]; then
      log "Pulling ${repo}..."
      git -C "${target}" fetch origin "${GIT_BRANCH}:refs/remotes/origin/${GIT_BRANCH}"
      git -C "${target}" checkout -B "${GIT_BRANCH}" "origin/${GIT_BRANCH}"
    else
      log "Cloning ${repo}..."
      git clone -b "${GIT_BRANCH}" "${GIT_ORG}/${repo}.git" "${target}"
    fi
  done
else
  log "Skipping git clone/pull (--skip-pull)."
fi

# ── 4. Bootstrap .env.prod from .env.prod.example if missing ─────────────────
if [[ ! -f "${ENV_FILE}" ]]; then
  [[ -f "${ENV_EXAMPLE}" ]] || die "Missing ${ENV_EXAMPLE}"
  log "Creating ${ENV_FILE} with generated secrets..."
  (umask 077 && python3 - "${ENV_EXAMPLE}" "${ENV_FILE}" <<'PYEOF'
import secrets
import sys

src_path, dst_path = sys.argv[1], sys.argv[2]
out_lines = []
with open(src_path, "r", encoding="utf-8") as f:
    for line in f:
        if "=" in line and not line.lstrip().startswith("#"):
            key, val = line.split("=", 1)
            if val.strip() == "CHANGE_ME_AUTO_GENERATED":
                # Hex-only secrets avoid URL parsing issues in PostgreSQL DSNs
                token_len = 16 if (key.endswith("_PASS") or key.endswith("_PASSWORD")) else 32
                line = f"{key}={secrets.token_hex(token_len)}\n"
        out_lines.append(line)

with open(dst_path, "w", encoding="utf-8", newline="\n") as f:
    f.writelines(out_lines)
PYEOF
  )
  chmod 600 "${ENV_FILE}"
  log "Generated ${ENV_FILE}. Please set LETSENCRYPT_EMAIL in ${ENV_FILE} and re-run!"
  exit 0
fi

# ── 5. Load & validate .env.prod ─────────────────────────────────────────────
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
  die "Set a real LETSENCRYPT_EMAIL in ${ENV_FILE} before deploying (Let's Encrypt rejects placeholder emails)."
fi

if grep -q "CHANGE_ME_AUTO_GENERATED" "${ENV_FILE}"; then
  die "Found unreplaced CHANGE_ME_AUTO_GENERATED in ${ENV_FILE}. Replace all placeholders first."
fi

# ── 6. Generate RSA-2048 keypair & distribute public.key.pem to satellites ───
ID_KEYS_DIR="${WORKSPACE_DIR}/smart-ppe-identity-service/keys"
PRIV_KEY="${ID_KEYS_DIR}/private.key.pem"
PUB_KEY="${ID_KEYS_DIR}/public.key.pem"
mkdir -p "${ID_KEYS_DIR}"

if [[ ! -f "${PRIV_KEY}" || ! -f "${PUB_KEY}" ]]; then
  log "Generating RS256 2048-bit keypair for Identity Service..."
  (umask 077 && openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "${PRIV_KEY}")
  openssl rsa -in "${PRIV_KEY}" -pubout -out "${PUB_KEY}"
fi

# Node/appuser inside containers runs as UID 1000; lock down private key to owner-only (0600)
chmod 644 "${PUB_KEY}"
if [[ "$(id -u)" -eq 0 ]]; then
  chown 1000:1000 "${PRIV_KEY}"
fi
chmod 600 "${PRIV_KEY}"

for svc in "${SATELLITE_SERVICES[@]}"; do
  svc_keys_dir="${WORKSPACE_DIR}/smart-ppe-${svc}-service/keys"
  mkdir -p "${svc_keys_dir}"
  cp "${PUB_KEY}" "${svc_keys_dir}/public.key.pem"
  chmod 644 "${svc_keys_dir}/public.key.pem"
done
log "Distributed public.key.pem to all 6 satellite services."

# ── 7. Render production Traefik configs into traefik/generated/ ──────────────
GEN_DIR="${INFRA_DIR}/traefik/generated"
mkdir -p "${GEN_DIR}"

(umask 077 && python3 - "${INFRA_DIR}/traefik/traefik.prod.yml.tmpl" "${GEN_DIR}/traefik.prod.yml" \
  "${INFRA_DIR}/traefik/dynamic.prod.yml.tmpl" "${GEN_DIR}/dynamic.prod.yml" <<'PYEOF'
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
        print(f"[deploy-vm] ERROR: Invalid IP/CIDR in TRUSTED_PROXY_IPS: {entry!r} ({exc})", file=sys.stderr)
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

chmod 600 "${GEN_DIR}/dynamic.prod.yml"
chmod 644 "${GEN_DIR}/traefik.prod.yml"
log "Rendered Traefik configs in ${GEN_DIR}."

# ── 8. Start infra tier, sync DB user passwords, and ensure MinIO bucket ─────
log "Starting core infrastructure (postgres, redis, kafka, minio)..."
dc up -d ppe-postgres ppe-redis ppe-kafka ppe-kafka-init ppe-minio

log "Waiting for PostgreSQL to become healthy..."
for _ in $(seq 1 30); do
  if dc exec -T ppe-postgres pg_isready -U "${PPE_POSTGRES_USER:-postgres}" >/dev/null 2>&1; then
    break
  fi
  sleep 2
done
dc exec -T ppe-postgres pg_isready -U "${PPE_POSTGRES_USER:-postgres}" >/dev/null 2>&1 || die "PostgreSQL did not become healthy in time."

log "Syncing per-service PostgreSQL passwords from .env.prod..."
dc exec -T \
  -e PPE_IDENTITY_DB_PASS="${PPE_IDENTITY_DB_PASS}" \
  -e PPE_SITE_DB_PASS="${PPE_SITE_DB_PASS}" \
  -e PPE_CAMERA_DB_PASS="${PPE_CAMERA_DB_PASS}" \
  -e PPE_INCIDENT_DB_PASS="${PPE_INCIDENT_DB_PASS}" \
  -e PPE_MEDIA_DB_PASS="${PPE_MEDIA_DB_PASS}" \
  -e PPE_REPORTING_DB_PASS="${PPE_REPORTING_DB_PASS}" \
  -e PPE_NOTIFICATION_DB_PASS="${PPE_NOTIFICATION_DB_PASS}" \
  ppe-postgres psql -v ON_ERROR_STOP=1 -U "${PPE_POSTGRES_USER:-postgres}" <<'SQL'
\getenv identity_pass PPE_IDENTITY_DB_PASS
\getenv site_pass PPE_SITE_DB_PASS
\getenv camera_pass PPE_CAMERA_DB_PASS
\getenv incident_pass PPE_INCIDENT_DB_PASS
\getenv media_pass PPE_MEDIA_DB_PASS
\getenv reporting_pass PPE_REPORTING_DB_PASS
\getenv notification_pass PPE_NOTIFICATION_DB_PASS
ALTER USER ppe_identity_user WITH PASSWORD :'identity_pass';
ALTER USER ppe_site_user WITH PASSWORD :'site_pass';
ALTER USER ppe_camera_user WITH PASSWORD :'camera_pass';
ALTER USER ppe_incident_user WITH PASSWORD :'incident_pass';
ALTER USER ppe_media_user WITH PASSWORD :'media_pass';
ALTER USER ppe_reporting_user WITH PASSWORD :'reporting_pass';
ALTER USER ppe_notification_user WITH PASSWORD :'notification_pass';
SQL

log "Ensuring uuid_generate_v7() function and ownership on all 7 databases..."
dc exec -T ppe-postgres psql -v ON_ERROR_STOP=1 -U "${PPE_POSTGRES_USER:-postgres}" < "${SCRIPT_DIR}/init-uuidv7.sql" >/dev/null

BUCKET_EVIDENCES="${PPE_MINIO_BUCKET_EVIDENCES:-ppe-evidences}"
BUCKET_MODELS="${PPE_MINIO_BUCKET_MODELS:-ppe-models}"
BUCKET_DATASETS="${PPE_MINIO_BUCKET_DATASETS:-ppe-datasets}"
log "Ensuring private MinIO buckets ('${BUCKET_EVIDENCES}', '${BUCKET_MODELS}', '${BUCKET_DATASETS}') and ILM policies..."
MINIO_READY=false
for _ in $(seq 1 15); do
  if dc exec -T ppe-minio mc alias set local http://127.0.0.1:9000 "${PPE_MINIO_ROOT_USER}" "${PPE_MINIO_ROOT_PASSWORD}" >/dev/null 2>&1; then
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
[[ "${MINIO_READY}" == "true" ]] || die "MinIO did not become ready in time to configure '${BUCKET_EVIDENCES}', '${BUCKET_MODELS}', '${BUCKET_DATASETS}'."

# ── 9. Build microservice images & run pre-start Prisma migrations ───────────
log "Building all application container images..."
dc build identity-service site-service camera-service incident-service media-service reporting-service notification-service ai-service

log "Running Prisma migrations on all 7 microservice databases..."
NODE_SERVICES=(
  "identity-service"
  "site-service"
  "camera-service"
  "incident-service"
  "media-service"
  "reporting-service"
  "notification-service"
)
for svc in "${NODE_SERVICES[@]}"; do
  log "Migrating ${svc}..."
  dc run --rm -T --no-deps "${svc}" ./node_modules/.bin/prisma migrate deploy
done

log "Starting all microservices, AI service & Traefik gateway..."
dc up -d --remove-orphans
dc restart traefik

log "Seeding reporting-service default templates and AI model metadata..."
dc exec -T reporting-service ./node_modules/.bin/tsx prisma/seed.ts

# ── 11. Summary & quick check ────────────────────────────────────────────────
log "Container status:"
dc ps

log "Testing HTTPS health endpoint (may take ~15s on first boot for Let's Encrypt cert)..."
sleep 5
curl -fsS "https://${API_DOMAIN}/api/v1/health" && echo "" || log "Healthcheck not yet ready — check: docker compose --env-file .env.prod -f docker-compose.prod.yml logs -f traefik identity-service"

cat <<EOF

================================================================================
 DEPLOYMENT FINISHED
================================================================================
 API Gateway (HTTPS): https://${API_DOMAIN}
 AI Live Stream:      https://${API_DOMAIN}/api/live/...
 AI Models & Upload:  https://${API_DOMAIN}/api/models | /api/upload
 Frontend (CORS):     ${FRONTEND_URL}

 NEXT STEPS:
 1. Seed initial Admin & RBAC data once (see DEPLOY_AZURE.md):
    docker compose --env-file .env.prod -f docker-compose.prod.yml exec -e NODE_ENV=development identity-service ./node_modules/.bin/tsx prisma/seed.ts
 2. Configure Vercel env vars for fe-ppe:
    NEXT_PUBLIC_API_BASE_URL=${FRONTEND_URL}/api/v1
    NEXT_PUBLIC_APP_URL=${FRONTEND_URL}
    API_PROXY_URL=https://${API_DOMAIN}
    AI_ENGINE_URL=https://${API_DOMAIN}
    AI_SANDBOX_URL=https://${API_DOMAIN}
    TRAEFIK_PING_URL=https://${API_DOMAIN}/api/v1/health
    MINIO_HEALTH_URL=https://${API_DOMAIN}/minio/health/live
================================================================================
EOF
