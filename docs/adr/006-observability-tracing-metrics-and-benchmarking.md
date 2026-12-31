# ADR-006: Lightweight Distributed Tracing, Prometheus Metrics, and Reproducible Load Benchmarking

- **Status**: Accepted
- **Date**: 2026-12-31
- **Scope**: `smart-ppe-shared-contracts`, all 7 Node.js microservices, `smart-ppe-ai-service`, `smart-ppe-infra`

## Context

In a multi-repo microservices platform spanning Traefik v3, seven Node.js services, a Python computer-vision engine, PostgreSQL (database-per-service), Redis, Kafka (KRaft), and MinIO, debugging cross-service latency or lost violation events across unstructured console logs is slow and error-prone. At the same time, our deployment footprint runs on modest single-VM production hardware and developer laptops, so adding a heavy OpenTelemetry Collector + Jaeger/Tempo/Loki stack would compete with PyTorch/YOLO memory and CPU budgets.

## Decision

1. **Lightweight Correlation Tracing (`x-trace-id` / `x-request-id`)**
   - Standardize a single correlation ID (time-ordered UUIDv7, validated against `^[a-zA-Z0-9._:-]{1,128}$` to prevent CRLF/log injection) echoed in both `X-Trace-Id` and `X-Request-Id`.
   - In Node.js services, propagate context across async boundaries using `node:async_hooks` `AsyncLocalStorage` (`trace-context.helper.ts`, synced via `@smart-ppe/common`).
   - In `smart-ppe-ai-service` (Python), propagate context using `contextvars.ContextVar` (`app/observability.py`).
   - Propagate trace IDs across HTTP M2M calls (`buildTraceHeaders()`), Transactional Outbox rows (stored as `_traceId` inside `outbox_events.payload` to avoid schema migrations and preserve backward compatibility), Kafka event envelopes (`traceId`), and Kafka headers (`x-trace-id`, `x-request-id`), including DLQ records.

2. **Zero-Dependency Structured JSON Logging**
   - Implement `structured-logger.helper.ts` in `@smart-ppe/common` and `JsonLogFormatter` in Python emitting single-line JSON logs containing `timestamp`, `level`, `service`, `traceId`, `requestId`, and `message`.
   - Recursively redact sensitive keys (`password`, `secret`, `token`, `authorization`, `cookie`, `privateKey`, `apiKey`, `signature`) and sanitize credentials from query strings and RTSP URLs.

3. **Internal-Only Prometheus & Provisioned Grafana**
   - Instrument all 7 Node.js services with isolated `prom-client` registries (`http_requests_total`, `http_request_duration_seconds` with route normalization to prevent cardinality explosion, `http_requests_in_flight`, plus Node default metrics) and domain counters (`ppe_auth_events_total`, `ppe_kafka_messages_total`, `ppe_outbox_events_published_total`, `ppe_incidents_ingested_total`, `ppe_notifications_dispatched_total`).
   - Instrument `smart-ppe-ai-service` with `prometheus-client` (`ai_http_requests_total`, `ai_http_request_duration_seconds`, `ai_active_camera_sessions`, `ai_inference_duration_seconds`, `ai_violations_emitted_total`).
   - Enable Traefik v3 Prometheus metrics on internal entrypoint `:8082`.
   - Keep `/metrics` and Prometheus strictly internal to `ppe_infra_net` (no public Traefik routes or host ports in production; optional `METRICS_TOKEN` bearer guard supported).
   - Cap both `ppe-prometheus` (7-day / 512 MB retention) and `ppe-grafana` at `256m` RAM and `0.5` CPU each. Bind production Grafana to `127.0.0.1:3001` for SSH tunnel access with sign-up and anonymous access disabled.
   - Provision Prometheus datasource and two dashboards (*System Overview & HTTP RED*, *Event Pipeline, Outbox & AI Vision*) as code in `monitoring/`.

4. **Reproducible Containerized k6 Benchmarks**
   - Maintain three k6 scenarios under `benchmarks/k6/` executed via Docker `grafana/k6:latest` on `ppe_infra_net`: (1) read-heavy offline RS256 JWKS verification through Traefik, (2) AI violation ingestion burst with parallel duplicate idempotency verification, and (3) mixed 80% read / 20% ingestion stress.
   - Tag synthetic events with `benchmark-k6` and clean them safely afterward using `benchmarks/cleanup-benchmark-data.sql` without truncating or mutating real records.

## Trade-offs

- **No span waterfall UI**: Correlation IDs connect every log line and event across services instantly via `jq`/`grep`, but do not render sub-millisecond Jaeger span waterfalls.
- **No DB migration for `trace_id`**: Storing `_traceId` inside `outbox_events.payload` guarantees zero-downtime rollout across existing databases at the cost of not having a dedicated B-tree index on `trace_id`.

## Consequences

- Cross-service requests, AI detections, Kafka messages, outbox relays, and DLQ records are traceable end-to-end with one `traceId`.
- Real performance baselines and bottlenecks are captured reproducibly in [`benchmarks/RESULTS.md`](../../benchmarks/RESULTS.md).
- Production observability overhead stays bounded (~512 MB total container RAM limit for Prometheus + Grafana) with zero unauthenticated public telemetry exposure.
