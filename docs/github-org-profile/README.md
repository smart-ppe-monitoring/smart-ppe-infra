# Smart PPE Monitoring

**English** | [Tiếng Việt](./README.vi.md)

[![Live Demo](https://img.shields.io/badge/Live_Demo-fe--ppe.vercel.app-0ea5e9?style=flat-square&logo=vercel)](https://fe-ppe.vercel.app)
[![Architecture](https://img.shields.io/badge/Architecture-Event--Driven_Microservices-1e293b?style=flat-square)](https://github.com/smart-ppe-monitoring/smart-ppe-infra/tree/develop/docs/adr)
[![Security](https://img.shields.io/badge/HTTP_Observatory-B%2B_(80%2F100)-22c55e?style=flat-square)](https://developer.mozilla.org/en-US/observatory/analyze?host=fe-ppe.vercel.app)
[![CI/CD](https://img.shields.io/badge/CI%2FCD-GitHub_Actions-2088FF?style=flat-square&logo=githubactions&logoColor=white)](https://github.com/smart-ppe-monitoring)

Real-time **Personal Protective Equipment (PPE) & Workplace Safety Monitoring** platform powered by computer vision (YOLO11 + Isolated ByteTrack), an event-driven microservices architecture (Apache Kafka KRaft + PostgreSQL 16 + Redis + MinIO), and a Next.js 16 operational control plane.

> **Ready to explore?** Visit the live frontend at **[fe-ppe.vercel.app](https://fe-ppe.vercel.app)** (if a read-only demo account is configured on the deployment, click **Fill Demo Credentials** on the login page).

---

## System Architecture

```mermaid
flowchart TB
    Browser["Web Control Plane (fe-ppe · Next.js 16 / Vercel)"]
    Gateway["Traefik v3 API Gateway (TLS, Rate Limit, Origin Secret)"]

    subgraph Core["Microservices (Node.js / Express / Prisma · Database-per-Service)"]
        Identity["Identity Service (:9999)<br/>RS256 JWKS · RBAC · 2FA"]
        Site["Site Service (:8891)<br/>Sites · Zones · Rule Catalog"]
        Camera["Camera Service (:8892)<br/>Streams · Health"]
        Incident["Incident Service (:8893)<br/>Lifecycle · Evidence · Outbox"]
        Media["Media Service (:8890)<br/>Presigned URLs · Cleanup"]
        Reporting["Reporting Service (:8894)<br/>Analytics · PDF/Excel · AI Registry"]
        Notif["Notification Service (:8889)<br/>Plugin Channels · Alert Routing"]
    end

    AI["AI Worker (Python / FastAPI)<br/>YOLO11 · Shared VRAM · Isolated ByteTrack"]

    subgraph Infra["Infrastructure Backbone"]
        PG[("PostgreSQL 16<br/>7 Logical DBs · UUIDv7")]
        Kafka[("Apache Kafka (KRaft)<br/>Event Bus")]
        Redis[("Redis 7<br/>Revocation · Cache · Queues")]
        MinIO[("MinIO S3 (Private)<br/>evidences · models · datasets")]
    end

    Browser -->|"HTTPS / HttpOnly Cookies / SSE"| Gateway
    Gateway --> Core
    Gateway --> AI
    Core --> PG
    Core --> Redis
    AI -->|"ppe.violation.detected"| Kafka
    Core <-->|"Transactional Outbox & Events"| Kafka
    AI <-->|"Hot-Reload Rules & Revocation"| Redis
    Media <--> MinIO
    AI -->|"Upload Evidence / Read Video"| MinIO
    Notif -->|"SSE / Email / Zalo Bot / Webhook"| Browser
```

---

## Engineering Highlights

- **Decentralized Auth (RS256 JWKS + Instant Revocation):** Satellite services verify JWTs locally offline via `/.well-known/jwks.json` with zero HTTP bottleneck back to Identity Service, while distributed Redis/Kafka revocation timestamps invalidate compromised sessions immediately.
- **Database-per-Service & Zero-Loss Events:** 7 isolated PostgreSQL 16 databases using native `uuid_generate_v7()` keys, connected via Apache Kafka (KRaft), Transactional Outbox (`outbox_events`), idempotent consumers (`@unique violationId` + `P2002`), and an AI-side SQLite offline buffer with dead-letter isolation.
- **Data-Driven Safety Rules & 3-Tier Inheritance:** Dynamic `SafetyRuleCatalog` paired with `ruleConfigs[]` arrays (`Site -> Zone -> Camera` overrides), shift schedules, `ModelCapability` UI gating, and selective hot-reload that preserves active violation streaks for unchanged rules.
- **Shared-VRAM Multi-Model AI Engine:** Per-camera `_IsolatedBYTETracker` instances decoupled from shared YOLO weights in VRAM, supporting multi-model rule strategies (`PPE_BODY_REGION`, `POLYGON_ROI`, `STANDALONE_EVENT`, `POSE_BEHAVIOR`) and deterministic camera sharding across worker replicas.
- **Defense-in-Depth Security:** Private MinIO buckets with presigned URLs, DNS-pinned SSRF protection for outbound webhooks, fail-closed RBAC & API-key least privilege, gateway origin enforcement, RTSP credential masking, and automated security regression suites in CI.

---

## Repository Map (11 Repositories)

| Repository | Stack | Role |
| :--- | :--- | :--- |
| [`smart-ppe-infra`](https://github.com/smart-ppe-monitoring/smart-ppe-infra) | Docker, Traefik v3, Kafka, Postgres, Redis, MinIO | Infrastructure orchestration, gateway config, deploy scripts & **ADRs** |
| [`fe-ppe`](https://github.com/smart-ppe-monitoring/fe-ppe) | Next.js 16, React 19, TypeScript, Tailwind v4 | Operational dashboard, live camera studio, ROI drawer & design system |
| [`smart-ppe-ai-service`](https://github.com/smart-ppe-monitoring/smart-ppe-ai-service) | Python, FastAPI, YOLO11, ByteTrack | Video inference, tracking, strategy rule engine & streaming API |
| [`smart-ppe-identity-service`](https://github.com/smart-ppe-monitoring/smart-ppe-identity-service) | Node.js, Express, Prisma | Auth, RS256 JWKS, 59 RBAC permissions, 2FA, audit logs & cron jobs |
| [`smart-ppe-site-service`](https://github.com/smart-ppe-monitoring/smart-ppe-site-service) | Node.js, Express, Prisma | Sites, zones, ROI polygons, `SafetyRuleCatalog` & 3-tier policies |
| [`smart-ppe-camera-service`](https://github.com/smart-ppe-monitoring/smart-ppe-camera-service) | Node.js, Express, Prisma | Camera registry, masked stream URLs & health monitoring |
| [`smart-ppe-incident-service`](https://github.com/smart-ppe-monitoring/smart-ppe-incident-service) | Node.js, Express, Prisma | Violation ingestion, human review workflow, evidence & outbox |
| [`smart-ppe-media-service`](https://github.com/smart-ppe-monitoring/smart-ppe-media-service) | Node.js, Express, Prisma, Sharp | Private MinIO/S3 presigned URLs, transforms & orphan cleanup |
| [`smart-ppe-reporting-service`](https://github.com/smart-ppe-monitoring/smart-ppe-reporting-service) | Node.js, Express, Prisma | Dynamic compliance stats, CSV/Excel/PDF exports & AI Model Registry |
| [`smart-ppe-notification-service`](https://github.com/smart-ppe-monitoring/smart-ppe-notification-service) | Node.js, Express, Prisma, BullMQ | Channel plugin engine (In-App SSE, Email, Zalo Bot, Webhook) & routing |
| [`smart-ppe-shared-contracts`](https://github.com/smart-ppe-monitoring/smart-ppe-shared-contracts) | TypeScript, Zod | Shared DTOs, error codes, constants & validation helpers (`@smart-ppe/common`) |

---

## Architecture Decision Records (ADRs)

Read the key design decisions and explicit trade-offs in [`smart-ppe-infra/docs/adr/`](https://github.com/smart-ppe-monitoring/smart-ppe-infra/tree/develop/docs/adr):

- [ADR-001: Decentralized RS256 JWKS & Distributed Revocation](https://github.com/smart-ppe-monitoring/smart-ppe-infra/blob/develop/docs/adr/001-decentralized-rs256-jwks-and-revocation.md)
- [ADR-002: Database-per-Service & Transactional Outbox](https://github.com/smart-ppe-monitoring/smart-ppe-infra/blob/develop/docs/adr/002-database-per-service-and-transactional-outbox.md)
- [ADR-003: Data-Driven Safety Rule Catalog & 3-Tier Inheritance](https://github.com/smart-ppe-monitoring/smart-ppe-infra/blob/develop/docs/adr/003-data-driven-safety-rule-catalog-and-inheritance.md)
- [ADR-004: Shared-VRAM Multi-Model AI & Isolated ByteTrack](https://github.com/smart-ppe-monitoring/smart-ppe-infra/blob/develop/docs/adr/004-shared-vram-multi-model-ai-and-isolated-bytetrack.md)
- [ADR-005: Defense-in-Depth Security Hardening](https://github.com/smart-ppe-monitoring/smart-ppe-infra/blob/develop/docs/adr/005-defense-in-depth-security-hardening.md)
