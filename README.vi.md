# smart-ppe-infra

[English](./README.md) | **Tiếng Việt**

Trung tâm điều phối hạ tầng, **Traefik v3 API Gateway**, Docker Compose, tự động hóa triển khai và lưu trữ tập trung **Quyết định Kiến trúc (ADRs)** cho nền tảng multi-repo **Smart PPE Monitoring**.

[![Live Demo](https://img.shields.io/badge/Live_Demo-fe--ppe.vercel.app-0ea5e9?style=flat-square&logo=vercel)](https://fe-ppe.vercel.app)
[![ADRs](https://img.shields.io/badge/ADRs-5_Accepted-1e293b?style=flat-square)](./docs/adr/README.md)
[![Gateway](https://img.shields.io/badge/Gateway-Traefik_v3-24A1C1?style=flat-square&logo=traefikproxy&logoColor=white)](./traefik)

---

## Tổng quan Kiến trúc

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

## Các Thành phần Hạ tầng

| Thành phần | Công nghệ | Cổng mặc định | Trách nhiệm |
| :--- | :--- | :---: | :--- |
| **API Gateway** | Traefik v3 | `80`, `8080` | TLS, rate limiting, chèn `X-Gateway-Secret`, chặn đường dẫn nội bộ `/internal/*` |
| **Cơ sở dữ liệu** | PostgreSQL 16 | `5433` | 7 logical DBs cô lập (`identity`, `site`, `camera`, `incident`, `media`, `reporting`, `notification`) với `uuid_generate_v7()` |
| **Event Bus** | Apache Kafka (KRaft) | `19092` (host), `29092` (nội bộ) | Kênh bất đồng bộ (`ppe.violation.detected`, `ppe.incident.status_changed`, `ppe.auth.revocation_event`, `ppe.catalog.updated`, `ppe.rules.updated`, `ppe.ai_model.deployed`) |
| **Kafka UI** | Provectus Kafka UI | `8088` | Giám sát topics, partitions, consumer groups và sự kiện |
| **Object Storage** | MinIO (S3-compatible) | `9000` (API), `9001` (Console) | 3 bucket private (`ppe-evidences`, `ppe-models`, `ppe-datasets`) kèm chính sách vòng đời ILM riêng |
| **Cache & Queues** | Redis 7 Alpine | `6379` | Lưu mốc thu hồi JWT phân tán, hàng đợi BullMQ, Pub/Sub đồng bộ nóng |

> **Bảo mật cấu hình:** Tuyệt đối không dùng mật khẩu mặc định khi triển khai production. Sao chép `.env.example` thành `.env` và cấu hình đầy đủ bí mật trước khi chạy. Cổng PostgreSQL và Redis được khóa chặt vào `127.0.0.1`.

---

## Bản đồ 11 Repositories

| Repository | Cổng / Chế độ | Trách nhiệm chính |
| :--- | :---: | :--- |
| `smart-ppe-infra` | `:80/:8080` | Hạ tầng, Traefik gateway, script deploy, ADRs & mẫu Org Profile |
| [`fe-ppe`](https://github.com/smart-ppe-monitoring/fe-ppe) | `:3000` / Vercel | Giao diện điều hành Next.js 16, Camera Studio & Design System |
| [`smart-ppe-ai-service`](https://github.com/smart-ppe-monitoring/smart-ppe-ai-service) | Worker / `:8000` | YOLO11 + Isolated ByteTrack, Strategy Engine, đa mô hình dùng chung VRAM |
| [`smart-ppe-identity-service`](https://github.com/smart-ppe-monitoring/smart-ppe-identity-service) | `:9999` | Auth, RS256 JWKS, 59 quyền RBAC, 2FA, audit logs, bảo trì & cron jobs |
| [`smart-ppe-site-service`](https://github.com/smart-ppe-monitoring/smart-ppe-site-service) | `:8891` | Công trường, khu vực, polygon vùng cấm, `SafetyRuleCatalog`, kế thừa 3 tầng |
| [`smart-ppe-camera-service`](https://github.com/smart-ppe-monitoring/smart-ppe-camera-service) | `:8892` | Quản lý camera, che mật khẩu RTSP/HLS/`media://`, kiểm tra sức khỏe luồng |
| [`smart-ppe-incident-service`](https://github.com/smart-ppe-monitoring/smart-ppe-incident-service) | `:8893` | Vòng đời sự cố, duyệt True/False Alarm, toàn vẹn bằng chứng, Transactional Outbox |
| [`smart-ppe-media-service`](https://github.com/smart-ppe-monitoring/smart-ppe-media-service) | `:8890` | Presigned URL MinIO private, xử lý ảnh Sharp, dọn tệp mồ côi BullMQ |
| [`smart-ppe-reporting-service`](https://github.com/smart-ppe-monitoring/smart-ppe-reporting-service) | `:8894` | Thống kê tuân thủ động, xuất CSV/Excel/PDF, AI Model Registry & `capabilities` |
| [`smart-ppe-notification-service`](https://github.com/smart-ppe-monitoring/smart-ppe-notification-service) | `:8889` | Kiến trúc Plugin kênh gửi (`IN_APP`, `EMAIL`, `ZALO_BOT`, `WEBHOOK`) & định tuyến |
| [`smart-ppe-shared-contracts`](https://github.com/smart-ppe-monitoring/smart-ppe-shared-contracts) | Thư viện | DTOs, Zod schemas, mã lỗi, hằng số & helper dùng chung (`@smart-ppe/common`) |

---

## Khởi chạy Nhanh

### 1. Tải các repository vệ tinh

```bash
./clone-all.bat
```

### 2. Cấu hình môi trường & Gateway

```bash
cp .env.example .env
# Điền các giá trị bí mật trong .env (PostgreSQL, Redis, MinIO, GATEWAY_INTERNAL_SECRET, INTERNAL_SERVICE_TOKEN)

# Đồng bộ cấu hình routing động cho Traefik
node scripts/sync-traefik-config.js
```

### 3. Khởi động hệ thống

**Cách A — Chạy toàn bộ bằng Docker Compose (14 containers gồm cả AI Worker)**
```bash
docker compose up -d --build
```

**Cách B — Chế độ lai (Tiết kiệm RAM: Hạ tầng Docker + Node.js microservices local)**
```bash
./start-all.bat
# Dừng an toàn:
./stop-all.bat
```

### 4. Đường dẫn kiểm tra

- **API Gateway:** `http://localhost:80`
- **Swagger UI hợp nhất (chỉ môi trường dev):** `http://localhost:80/api/docs`
- **Traefik Dashboard:** `http://localhost:8080`
- **Kafka UI:** `http://localhost:8088`
- **MinIO Console:** `http://localhost:9001`
- **Kiểm thử E2E:** `./test-all.bat`

---

## Triển khai & Tự động hóa

Production chạy trên Azure VM sau Traefik TLS và triển khai tự động qua GitHub Actions gọi `scripts/deploy-service.sh`:
- Khóa tiến trình bằng `flock` để tránh xung đột khi nhiều pipeline deploy song song.
- Chạy `prisma migrate deploy` trước khi thay container mới.
- Xác minh healthcheck, HTTPS `/api/v1/health`, `/minio/health/live` và chính sách private cho bucket MinIO.
- Tự động dọn Docker image dư và build cache khi dung lượng đĩa vượt ngưỡng an toàn.

---

## Tài liệu Kiến trúc & Mẫu Org Profile

- **Architecture Decision Records (ADRs):** [`./docs/adr/README.md`](./docs/adr/README.md)
- **Mẫu GitHub Organization Profile:** [`./docs/github-org-profile/`](./docs/github-org-profile/)

---

## Giám sát (Observability) & Benchmark Hiệu năng

Toàn bộ 7 Node.js microservices, `smart-ppe-ai-service` (Python) và Traefik v3 tích hợp lớp giám sát nhẹ (chi tiết tại [ADR-006](./docs/adr/006-observability-tracing-metrics-and-benchmarking.md)):

- **Trace ID phân tán:** Chuẩn UUIDv7 (`x-trace-id` / `x-request-id`) xuyên suốt HTTP M2M (`AsyncLocalStorage` / `contextvars`), Transactional Outbox (`_traceId`), Kafka envelope/headers và bản ghi DLQ.
- **Structured JSON Logging:** Log JSON một dòng không phụ thuộc thư viện nặng, tự động gắn `traceId` và che giấu dữ liệu nhạy cảm (token, secret, query params, thông tin RTSP).
- **Prometheus & Grafana nạp sẵn (~186 MiB RAM tổng):** Scrape `/metrics` nội bộ (`9/9` targets: Traefik + 7 Node services + AI service) kèm 2 dashboard Grafana dựng sẵn (*System Overview & HTTP RED*, *Event Pipeline, Outbox & AI Vision*). Trên Production, Grafana chỉ bind `127.0.0.1:3001` để truy cập qua SSH tunnel.

```bash
# Khởi chạy local kèm Prometheus (127.0.0.1:9090) & Grafana (127.0.0.1:3001)
docker compose -f docker-compose.yml -f docker-compose.observability.yml up -d
```

### Tóm tắt Kết quả Benchmark k6 Thực đo (Local Docker, `ppe_infra_net`)

| Kịch bản | Số request | RPS | P50 | P95 | Tỷ lệ lỗi | Echo Trace ID |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **01 — Read-Heavy & RS256 JWKS Offline** | 2,214 | 43.91/s | 19.85 ms | 159.90 ms | 0.00% | 100.00% |
| **02 — AI Violation Ingestion & Dedup Burst** | 335 | 16.43/s | 87.97 ms | **420.92 ms** *(trước: 1,102.87 ms)* | 0.00% (`304` tạo mới / `29` dedup qua Redis) | 100.00% |
| **03 — Mixed Stress (80% Read / 20% Ingest)** | 2,914 | 57.94/s | 24.35 ms (2xx) | 203.18 ms (2xx) | Ingest 0.00% / Read chỉ chạm 429 (0 lỗi 5xx) | 100.00% |

Chi tiết đầy đủ, snapshot CPU/RAM từng container, phân tích điểm nghẽn và lệnh chạy lại: [`./benchmarks/RESULTS.md`](./benchmarks/RESULTS.md).
