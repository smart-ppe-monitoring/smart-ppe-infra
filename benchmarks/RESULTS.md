# Load Benchmark Results (k6)

Real benchmark results collected against the full containerized **Smart PPE Monitoring** stack on Local Docker Desktop (`28.3.2`), connected on the internal bridge network `ppe_infra_net`.

- **Date**: 2026-12-31
- **Run ID**: `20261231154755`
- **Generator**: `grafana/k6:latest` (executed via Docker on `ppe_infra_net`)
- **Database Cleanup**: Verified — `736` synthetic incidents, `736` evidences, and `736` outbox rows removed (`remaining_benchmark_incidents = 0`).

---

## Container Resource Limits & Snapshot

Resource snapshot captured via `docker stats --no-stream` immediately after Scenario 03:

| Container | CPU % | Memory Usage / Limit |
| :--- | :---: | :---: |
| `app_gateway` (Traefik v3.3) | 0.00% | 49.62 MiB / 512 MiB |
| `identity_service` | 0.64% | 81.61 MiB / 512 MiB |
| `site_service` | 0.36% | 47.29 MiB / 512 MiB |
| `camera_service` | 0.40% | 37.46 MiB / 512 MiB |
| `incident_service` | 12.88% | 78.01 MiB / 512 MiB |
| `media_service` | 0.45% | 55.20 MiB / 512 MiB |
| `reporting_service` | 0.35% | 67.62 MiB / 512 MiB |
| `notification_service` | 0.64% | 78.74 MiB / 512 MiB |
| `ai_service` | 0.14% | 1.067 GiB / 4 GiB |
| `ppe_prometheus` | 0.21% | 36.85 MiB / 256 MiB |
| `ppe_grafana` | 0.06% | 149.20 MiB / 256 MiB |
| `ppe_postgres` | 1.64% | 223.90 MiB / 1 GiB |
| `ppe_redis` | 0.46% | 15.27 MiB / 512 MiB |
| `ppe_kafka` | 69.29% | 532.40 MiB / 1 GiB |
| `ppe_minio` | 0.04% | 158.20 MiB / 1 GiB |

> Total observability overhead (`ppe_prometheus` + `ppe_grafana`): **~186 MiB RAM** and **0.27% CPU**.

---

## Scenario Summary

| Scenario | VUs / Duration | Requests | RPS | P50 | P90 | P95 | Max | Error Rate | Trace ID Echo |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **01 — Read-Heavy & Offline RS256 JWKS** (via Traefik) | 0→30 VUs / 50s | 2,214 | 43.91/s | 19.85 ms | 117.78 ms | **159.90 ms** | 596.43 ms | **0.00%** | **100.00%** (2,213/2,213) |
| **02 — AI Violation Ingestion & Dedup Burst** (M2M internal, Redis fast-path) | 5 uniq + 10×3 dup / 20s | 335 | 16.43/s | 87.97 ms | 288.65 ms | **420.92 ms** *(was 1,102.87 ms)* | 617.43 ms | **0.00%** | **100.00%** (333/333) |
| **03 — Mixed Stress (80% Read / 20% Ingest)** | 0→40 VUs / 50s | 2,914 | 57.94/s | 3.80 ms (all) / 24.35 ms (2xx) | 62.58 ms | **129.71 ms** (all) / 203.18 ms (2xx) | 453.37 ms | Ingest **0.00%** / Read **67.93% (429 only)** | **100.00%** (2,912/2,912) |

---

## Key Verification Details

### Scenario 01 — Read-Heavy API & Offline JWKS Verification
- Logged in **once** inside `setup()` to obtain an RS256 JWT, then distributed reads across `GET /api/v1/incidents?limit=20`, `GET /api/v1/sites?limit=20`, and `GET /api/v1/statistics/summary` via Traefik v3.
- All thresholds passed: `http_req_duration p(95)=159.90ms < 250ms`, `http_req_failed=0.00% < 1%`, `trace_id_echoed_rate=100.00%`.
- `62.37 MB` transferred at `1.24 MB/s` with zero calls back to `identity-service` per request.

### Scenario 02 — AI Violation Ingestion & Concurrent Deduplication (Before vs After Redis `SET NX EX`)
- **Baseline (PostgreSQL `UNIQUE(violation_id)` only, Run `20261231154755`)**:
  - `312` requests (`15.32/s`), `281` created (`280` unique + `1` winning duplicate), `29` deduplicated via DB transaction contention.
  - `P90 = 577.94 ms`, `P95 = 1,102.87 ms` (threshold `< 500 ms` **FAIL**), `Max = 1,379.11 ms`.
- **After Redis `SET NX EX` Fast-Path (`smart-ppe-incident-service`, Run `20261231165700`)**:
  - `335` requests (`16.43/s`, **+7.2%**), `304` created (`303` unique + `1` winning duplicate), `29` deduplicated **entirely in Redis RAM** (`duplicate_burst` 30/30 finished in **0.3s**).
  - Live Prometheus counters (`ppe_incident_dedup_cache_total`): `miss_claimed=304`, `hit_inflight=9`, `hit_cached=20`, `bypass=0`, `error=0`.
  - All thresholds **PASS** (`p(95)=420.92ms < 500ms`, `http_req_failed=0.00% < 2%`, `trace_id_echoed_rate=100.00%`).

| Metric | Before (DB-only) | After (Redis `SET NX EX`) | Change |
| :--- | :---: | :---: | :---: |
| Requests / Throughput | 312 (`15.32/s`) | **335 (`16.43/s`)** | **+7.2% RPS** |
| P50 Latency | 70.73 ms | 87.97 ms | +17.24 ms (unique DB write variance) |
| P90 Latency | 577.94 ms | **288.65 ms** | **-50.1%** |
| P95 Latency | 1,102.87 ms | **420.92 ms** | **-61.8%** |
| Max Latency | 1,379.11 ms | **617.43 ms** | **-55.2%** |
| Threshold `p(95)<500ms` | ❌ FAIL | **✅ PASS** | Resolved |
| Error Rate / Trace Echo | 0.00% / 100.00% | **0.00% / 100.00%** | Preserved |
| Cleanup (`benchmark-k6`) | `736` rows deleted (suite) | `304` rows deleted (`0` remaining) | Verified |

### Scenario 03 — Mixed Stress & Rate-Limiter Behavior
- **Ingestion path (`kind:ingest`)**: `455` requests, **0.00% errors**.
- **Read path (`kind:read`)**: `2,457` requests, `788` HTTP `200`, `1,669` HTTP `429` (`rate_limited_429_total = 1,669`), **0 HTTP 5xx errors**.
- **Why HTTP 429 occurred**: The cumulative single-IP Redis rate limit (`3,000 req / 15 min` default) was reached cleanly after Scenario 01 (`2,214` gateway requests) + setup (`2`) + first `788` reads of Scenario 03 — proving distributed Redis rate limiting enforces its cap deterministically without starving the M2M ingestion path.

---

## Bottleneck Analysis & Next Optimization Steps

1. **✅ Implemented & Verified — Redis `SET NX EX` Fast-Path Deduplication (`incident-service`)**: Added `ViolationDedupCache` (`ppe:dedup:violation:<id>`) with `PENDING` inflight claiming (`EX 30 NX`), JSON summary caching (`EX 300`), error rollback (`DEL`), fail-open fallback to PostgreSQL `UNIQUE(violation_id)`, and Prometheus counter `ppe_incident_dedup_cache_total`. Scenario 02 `P95` dropped **-61.8%** (`1,102.87 ms` → **`420.92 ms`**) and `Max` dropped **-55.2%** (`1,379.11 ms` → **`617.43 ms`**), passing the `< 500 ms` threshold.
2. **Async Outbox Relay Spike (`ppe_kafka` CPU 69.29%)**: Immediately after ~736 events were committed, `OutboxWorker` flushed the backlog to Kafka cleanly, confirming durability with zero message loss. Tuning batch size and broker linger/compression (`lz4`/`snappy`) can lower Kafka CPU spikes at higher throughput.
3. **Single-IP Benchmark vs Real Traffic**: To measure raw Node.js + PostgreSQL read ceiling above `3,000 req / 15 min`, run Scenario 03 against a dedicated staging profile with relaxed `RATE_LIMIT_MAX_REQUESTS` (never disabled in production).

---

## Reproducing Locally

```powershell
# Start local stack with Prometheus (127.0.0.1:9090) and Grafana (127.0.0.1:3001)
docker compose -f docker-compose.yml -f docker-compose.observability.yml up -d

# Run all 3 k6 scenarios via Docker + automatic benchmark-k6 cleanup
$env:K6_PASSWORD = "<your-local-dev-admin-password>"
.\benchmarks\run-benchmarks.ps1 -Email "admin@ppe.local"
```

Linux/macOS equivalent: `K6_PASSWORD="<your-local-dev-admin-password>" bash benchmarks/run-benchmarks.sh`.
