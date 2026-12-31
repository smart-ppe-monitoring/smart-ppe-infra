#!/usr/bin/env bash
set -euo pipefail

# Run Smart PPE k6 benchmark suite via Docker (no local k6 install needed).
# Usage: K6_PASSWORD="..." bash benchmarks/run-benchmarks.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
RESULTS_DIR="${SCRIPT_DIR}/results"
mkdir -p "${RESULTS_DIR}"

if [[ -z "${K6_PASSWORD:-}" ]]; then
  echo "ERROR: Set K6_PASSWORD environment variable before running." >&2
  exit 1
fi

EMAIL="${K6_EMAIL:-admin@smart-ppe.local}"
RUN_ID="$(date +%Y%m%d%H%M%S)"

read_env_key() {
  local key="$1"
  if [[ -f "${INFRA_DIR}/.env" ]]; then
    grep -E "^${key}=" "${INFRA_DIR}/.env" | head -n1 | cut -d'=' -f2- | tr -d '"' | tr -d "'" || true
  fi
}

GW_SECRET="${GATEWAY_INTERNAL_SECRET:-$(read_env_key GATEWAY_INTERNAL_SECRET)}"
INT_TOKEN="${INTERNAL_SERVICE_TOKEN:-$(read_env_key INTERNAL_SERVICE_TOKEN)}"
PG_USER="${PPE_POSTGRES_USER:-$(read_env_key PPE_POSTGRES_USER)}"
PG_USER="${PG_USER:-postgres}"

for script in 01-read-jwks-auth 02-ai-ingestion-dedup 03-mixed-stress; do
  echo "[k6] === Scenario: ${script} ==="
  docker run --rm \
    --network ppe_infra_net \
    -v "${SCRIPT_DIR}/k6:/scripts:ro" \
    -v "${RESULTS_DIR}:/results" \
    -e "GATEWAY_URL=http://traefik:80" \
    -e "INCIDENT_INTERNAL_URL=http://incident-service:8893" \
    -e "K6_EMAIL=${EMAIL}" \
    -e "K6_PASSWORD=${K6_PASSWORD}" \
    -e "K6_RUN_ID=${RUN_ID}" \
    -e "GATEWAY_INTERNAL_SECRET=${GW_SECRET}" \
    -e "INTERNAL_SERVICE_TOKEN=${INT_TOKEN}" \
    grafana/k6:latest run --summary-export "/results/${script}.json" "/scripts/${script}.js" || true
done

docker stats --no-stream --format "table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}" > "${RESULTS_DIR}/docker-stats.txt"
docker exec -i ppe_postgres psql -U "${PG_USER}" -d ppe_incident_db < "${SCRIPT_DIR}/cleanup-benchmark-data.sql"
echo "[k6] Done. Summaries written to ${RESULTS_DIR}"
