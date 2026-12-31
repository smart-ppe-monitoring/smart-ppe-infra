# smart-ppe-infra

**English** | [Tiếng Việt](./README.vi.md)

Infrastructure orchestration, **Traefik v3 API Gateway**, Docker Compose stacks, deployment automation, and centralized **Architecture Decision Records (ADRs)** for the **Smart PPE Monitoring** multi-repo platform.

[![Live Demo](https://img.shields.io/badge/Live_Demo-fe--ppe.vercel.app-0ea5e9?style=flat-square&logo=vercel)](https://fe-ppe.vercel.app)
[![ADRs](https://img.shields.io/badge/ADRs-5_Accepted-1e293b?style=flat-square)](./docs/adr/README.md)
[![Gateway](https://img.shields.io/badge/Gateway-Traefik_v3-24A1C1?style=flat-square&logo=traefikproxy&logoColor=white)](./traefik)

---

## Architecture Overview

```mermaid
flowchart LR
    Client["fe-ppe (Next.js 16)"] --> GW["Traefik v3 Gateway (:80 / :8080)"]
    GW --> Services["7 Node.js Microservices (:8889-:9999)"]
    GW --> AI["smart-ppe-ai-service (FastAPI)"]
    Services --> PG[("PostgreSQL 16<br/>7 Logical DBs")]
    Services --> Redis[("Redis 7")]
    Services <--> Kafka[("Apache Kafka KRaft")]
    AI --> Kafka
    AI <--> Redis
    Services --> MinIO[("MinIO S3 (Private)<br/>3 Buckets + ILM")]
    AI --> MinIO
```

## Infrastructure Components

| Component | Technology | Default Port | Responsibility |
| :--- | :--- | :---: | :--- |
| **API Gateway** | Traefik v3 | `80`, `8080` | TLS termination, rate limiting, `X-Gateway-Secret` injection, internal-route blocking |
| **Database** | PostgreSQL 16 | `5433` | 7 isolated logical DBs (`identity`, `site`, `camera`, `incident`, `media`, `reporting`, `notification`) with native `uuid_generate_v7()` |
| **Event Bus** | Apache Kafka (KRaft) | `19092` (host), `29092` (net) | Partitioned async backbone (`ppe.violation.detected`, `ppe.incident.status_changed`, `ppe.auth.revocation_event`, `ppe.catalog.updated`, `ppe.rules.updated`, `ppe.ai_model.deployed`) |
| **Kafka UI** | Provectus Kafka UI | `8088` | Inspect topics, partitions, consumer groups, and messages |
| **Object Storage** | MinIO (S3-compatible) | `9000` (API), `9001` (Console) | Private buckets (`ppe-evidences`, `ppe-models`, `ppe-datasets`) with independent ILM lifecycle policies |
| **Cache & Queues** | Redis 7 Alpine | `6379` | Distributed token revocation timestamps, BullMQ queues, hot-reload Pub/Sub |

> **Credentials & Secrets:** Never use hardcoded passwords in production. Copy `.env.example` to `.env` and set strong values before launching. Database and Redis host ports bind strictly to `127.0.0.1`.

---

## Multi-Repo Platform Map (11 Repositories)

| Repository | Port / Mode | Primary Responsibility |
| :--- | :---: | :--- |
| `smart-ppe-infra` | `:80/:8080` | Infrastructure, Traefik gateway, deploy scripts, ADRs & Org Profile templates |
| [`fe-ppe`](https://github.com/smart-ppe-monitoring/fe-ppe) | `:3000` / Vercel | Next.js 16 operational control plane, live camera studio & Design System |
| [`smart-ppe-ai-service`](https://github.com/smart-ppe-monitoring/smart-ppe-ai-service) | Worker / `:8000` | YOLO11 + Isolated ByteTrack, Strategy Rule Engine, shared-VRAM multi-model inference |
| [`smart-ppe-identity-service`](https://github.com/smart-ppe-monitoring/smart-ppe-identity-service) | `:9999` | Auth, RS256 JWKS, 59 RBAC permissions, 2FA, audit logs, maintenance & cron jobs |
| [`smart-ppe-site-service`](https://github.com/smart-ppe-monitoring/smart-ppe-site-service) | `:8891` | Sites, zones, restricted-area polygons, `SafetyRuleCatalog`, 3-tier policies |
| [`smart-ppe-camera-service`](https://github.com/smart-ppe-monitoring/smart-ppe-camera-service) | `:8892` | Camera registry, masked RTSP/HLS/`media://` streams, health checks |
| [`smart-ppe-incident-service`](https://github.com/smart-ppe-monitoring/smart-ppe-incident-service) | `:8893` | Violation lifecycle, True/False Alarm review, evidence integrity, Transactional Outbox |
| [`smart-ppe-media-service`](https://github.com/smart-ppe-monitoring/smart-ppe-media-service) | `:8890` | Private MinIO presigned URLs, Sharp transforms, BullMQ orphan cleanup |
| [`smart-ppe-reporting-service`](https://github.com/smart-ppe-monitoring/smart-ppe-reporting-service) | `:8894` | Dynamic compliance stats, CSV/Excel/PDF exports, AI Model Registry & capabilities |
| [`smart-ppe-notification-service`](https://github.com/smart-ppe-monitoring/smart-ppe-notification-service) | `:8889` | Channel Provider Plugins (`IN_APP`, `EMAIL`, `ZALO_BOT`, `WEBHOOK`) & alert routing |
| [`smart-ppe-shared-contracts`](https://github.com/smart-ppe-monitoring/smart-ppe-shared-contracts) | Library | Shared DTOs, Zod schemas, error codes, constants & helpers (`@smart-ppe/common`) |

---

## Quick Start

### 1. Clone Sibling Repositories

```bash
# Windows (pulls all sibling repos on branch develop)
./clone-all.bat
```

### 2. Configure Environment & Gateway

```bash
cp .env.example .env
# Populate required secrets in .env (PostgreSQL, Redis, MinIO, GATEWAY_INTERNAL_SECRET, INTERNAL_SERVICE_TOKEN)

# Generate Traefik dynamic routing config
node scripts/sync-traefik-config.js
```

### 3. Run the Stack

**Option A — Full Docker Compose (14 containers including AI Worker)**
```bash
docker compose up -d --build
```

**Option B — Hybrid Mode (Lightweight RAM: Docker infra + local Node.js services)**
```bash
./start-all.bat
# Stop everything cleanly:
./stop-all.bat
```

### 4. Verify Infrastructure & APIs

- **API Gateway:** `http://localhost:80`
- **Unified Swagger UI (dev only):** `http://localhost:80/api/docs`
- **Traefik Dashboard:** `http://localhost:8080`
- **Kafka UI:** `http://localhost:8088`
- **MinIO Console:** `http://localhost:9001`
- **Comprehensive E2E Test:** `./test-all.bat`

---

## Deployment & Automation

Production runs on an Azure VM behind Traefik TLS termination with automated GitHub Actions CD via `scripts/deploy-service.sh`:
- Serialized with `flock` to prevent concurrent container rebuild conflicts.
- Runs `prisma migrate deploy` prior to swapping service containers.
- Validates container healthchecks, HTTPS `/api/v1/health`, `/minio/health/live`, and private MinIO bucket policies.
- Reclaims dangling Docker images and build cache automatically when disk usage crosses the safety threshold.

---

## Documentation & Templates

- **Architecture Decision Records (ADRs):** [`./docs/adr/README.md`](./docs/adr/README.md)
  - [ADR-001: Decentralized RS256 JWKS & Distributed Revocation](./docs/adr/001-decentralized-rs256-jwks-and-revocation.md)
  - [ADR-002: Database-per-Service & Transactional Outbox](./docs/adr/002-database-per-service-and-transactional-outbox.md)
  - [ADR-003: Data-Driven Safety Rule Catalog & 3-Tier Inheritance](./docs/adr/003-data-driven-safety-rule-catalog-and-inheritance.md)
  - [ADR-004: Shared-VRAM Multi-Model AI & Isolated ByteTrack](./docs/adr/004-shared-vram-multi-model-ai-and-isolated-bytetrack.md)
  - [ADR-005: Defense-in-Depth Security Hardening](./docs/adr/005-defense-in-depth-security-hardening.md)
- **GitHub Organization Profile Templates:** [`./docs/github-org-profile/`](./docs/github-org-profile/) (ready to push to `smart-ppe-monitoring/.github`)

---

## Observability & Performance Benchmarks

Every Node.js microservice, `smart-ppe-ai-service` (Python), and Traefik v3 share a lightweight observability layer documented in [ADR-006](./docs/adr/006-observability-tracing-metrics-and-benchmarking.md):

- **Distributed Trace ID:** Time-ordered UUIDv7 correlation ID (`x-trace-id` / `x-request-id`) propagated via `AsyncLocalStorage` (Node.js), `contextvars` (Python), M2M HTTP headers, Transactional Outbox payloads (`_traceId`), Kafka envelopes/headers, and DLQ records.
- **Structured JSON Logging:** Zero-dependency single-line JSON logs enriched with `traceId` and recursive redaction of secrets, tokens, query params, and RTSP credentials.
- **Prometheus & Provisioned Grafana (~186 MiB RAM combined):** Internal-only `/metrics` scraping (`9/9` targets: Traefik + 7 Node services + AI service) with two pre-built Grafana dashboards (*System Overview & HTTP RED*, *Event Pipeline, Outbox & AI Vision*). Production Grafana binds strictly to `127.0.0.1:3001` for SSH tunnel access.

```bash
# Local stack + lightweight Prometheus (127.0.0.1:9090) & Grafana (127.0.0.1:3001)
docker compose -f docker-compose.yml -f docker-compose.observability.yml up -d
```

### Real k6 Benchmark Summary (Local Docker, `ppe_infra_net`)

| Scenario | Requests | RPS | P50 | P95 | Error Rate | Trace ID Echo |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **01 — Read-Heavy & Offline RS256 JWKS** | 2,214 | 43.91/s | 19.85 ms | 159.90 ms | 0.00% | 100.00% |
| **02 — AI Violation Ingestion & Dedup Burst** | 335 | 16.43/s | 87.97 ms | **420.92 ms** *(was 1,102.87 ms)* | 0.00% (`304` created / `29` deduped in Redis) | 100.00% |
| **03 — Mixed Stress (80% Read / 20% Ingest)** | 2,914 | 57.94/s | 24.35 ms (2xx) | 203.18 ms (2xx) | Ingest 0.00% / Read 429 limit only (0 5xx) | 100.00% |

Full metrics, container CPU/RAM snapshot, bottleneck analysis, and reproduction steps: [`./benchmarks/RESULTS.md`](./benchmarks/RESULTS.md).
