# Architecture Decision Records (ADRs)

> **Tóm tắt tiếng Việt:** Thư mục này lưu giữ 6 Quyết định Kiến trúc cốt lõi của hệ thống **Smart PPE Monitoring**, giải thích bối cảnh, phương án được chọn, sự đánh đổi kỹ thuật (trade-offs) và vị trí triển khai thực tế trong mã nguồn.

This directory documents the foundational architectural decisions behind the **Smart PPE Monitoring** multi-repo platform. Each record captures the problem context, the chosen design, explicit trade-offs, and direct references to the implementing repositories.

## Index

| ID | Title | Status | Scope |
| :--- | :--- | :---: | :--- |
| [ADR-001](./001-decentralized-rs256-jwks-and-revocation.md) | Decentralized RS256 JWKS Authentication & Distributed Revocation | Accepted | Identity, 6 Node Satellites, AI Service |
| [ADR-002](./002-database-per-service-and-transactional-outbox.md) | Database-per-Service Isolation & Transactional Outbox on Kafka | Accepted | All Backend Services, Infra |
| [ADR-003](./003-data-driven-safety-rule-catalog-and-inheritance.md) | Data-Driven Safety Rule Catalog & 3-Tier Policy Inheritance | Accepted | Site, Reporting, Incident, AI, Frontend |
| [ADR-004](./004-shared-vram-multi-model-ai-and-isolated-bytetrack.md) | Shared-VRAM Multi-Model AI Pipeline & Isolated ByteTrack | Accepted | AI Service, Infra |
| [ADR-005](./005-defense-in-depth-security-hardening.md) | Defense-in-Depth Security Hardening (OWASP Top 10:2025 & API:2023) | Accepted | Gateway, All Services, Storage, Frontend |
| [ADR-006](./006-observability-tracing-metrics-and-benchmarking.md) | Lightweight Distributed Tracing, Prometheus Metrics & k6 Benchmarking | Accepted | Shared Contracts, All Services, AI, Infra |

## Format

Each ADR follows a concise four-part structure:
1. **Context** — The engineering constraint or failure mode being addressed.
2. **Decision** — The concrete architecture and contract adopted.
3. **Consequences & Trade-offs** — Both benefits and operational costs accepted.
4. **Implementation References** — Repositories and primary modules implementing the decision.
