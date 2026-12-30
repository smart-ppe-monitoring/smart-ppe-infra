# Smart PPE Monitoring

[English](./README.md) | **Tiếng Việt**

[![Live Demo](https://img.shields.io/badge/Live_Demo-fe--ppe.vercel.app-0ea5e9?style=flat-square&logo=vercel)](https://fe-ppe.vercel.app)
[![Architecture](https://img.shields.io/badge/Architecture-Event--Driven_Microservices-1e293b?style=flat-square)](https://github.com/smart-ppe-monitoring/smart-ppe-infra/tree/develop/docs/adr)
[![Security](https://img.shields.io/badge/HTTP_Observatory-B%2B_(80%2F100)-22c55e?style=flat-square)](https://developer.mozilla.org/en-US/observatory/analyze?host=fe-ppe.vercel.app)
[![CI/CD](https://img.shields.io/badge/CI%2FCD-GitHub_Actions-2088FF?style=flat-square&logo=githubactions&logoColor=white)](https://github.com/smart-ppe-monitoring)

Nền tảng **Giám sát An toàn Lao động & Trang bị Bảo hộ Cá nhân (PPE)** theo thời gian thực, kết hợp thị giác máy tính (YOLO11 + Isolated ByteTrack), kiến trúc microservices hướng sự kiện (Apache Kafka KRaft + PostgreSQL 16 + Redis + MinIO) và giao diện điều hành Next.js 16.

> **Trải nghiệm trực tiếp:** Truy cập **[fe-ppe.vercel.app](https://fe-ppe.vercel.app)** (nếu môi trường triển khai có cấu hình tài khoản Demo chỉ xem, bấm nút **Điền tài khoản Demo (Chỉ xem)** ngay tại trang đăng nhập).

---

## Kiến trúc Hệ thống

```mermaid
flowchart TB
    Browser["Giao diện Điều hành (fe-ppe · Next.js 16 / Vercel)"]
    Gateway["Traefik v3 API Gateway (TLS, Rate Limit, Origin Secret)"]

    subgraph Core["Cụm Microservices (Node.js / Express / Prisma · Database-per-Service)"]
        Identity["Identity Service (:9999)<br/>RS256 JWKS · RBAC · 2FA"]
        Site["Site Service (:8891)<br/>Công trường · Khu vực · Danh mục Quy tắc"]
        Camera["Camera Service (:8892)<br/>Quản lý Luồng · Sức khỏe Camera"]
        Incident["Incident Service (:8893)<br/>Vòng đời Sự cố · Bằng chứng · Outbox"]
        Media["Media Service (:8890)<br/>Presigned URLs · Xử lý ảnh & Dọn rác"]
        Reporting["Reporting Service (:8894)<br/>Thống kê · PDF/Excel · AI Model Registry"]
        Notif["Notification Service (:8889)<br/>Plugin Kênh gửi · Định tuyến Cảnh báo"]
    end

    AI["AI Worker (Python / FastAPI)<br/>YOLO11 · Shared VRAM · Isolated ByteTrack"]

    subgraph Infra["Hạ tầng Nền tảng"]
        PG[("PostgreSQL 16<br/>7 Logical DBs · UUIDv7")]
        Kafka[("Apache Kafka (KRaft)<br/>Event Bus")]
        Redis[("Redis 7<br/>Thu hồi Token · Cache · Queues")]
        MinIO[("MinIO S3 (Private)<br/>evidences · models · datasets")]
    end

    Browser -->|"HTTPS / HttpOnly Cookies / SSE"| Gateway
    Gateway --> Core
    Gateway --> AI
    Core --> PG
    Core --> Redis
    AI -->|"ppe.violation.detected"| Kafka
    Core <-->|"Transactional Outbox & Sự kiện"| Kafka
    AI <-->|"Hot-Reload Quy tắc & Revocation"| Redis
    Media <--> MinIO
    AI -->|"Tải bằng chứng / Đọc video"| MinIO
    Notif -->|"SSE / Email / Zalo Bot / Webhook"| Browser
```

---

## Điểm nhấn Kỹ thuật

- **Xác thực Phi tập trung (RS256 JWKS + Thu hồi Tức thì):** Các dịch vụ vệ tinh xác thực JWT offline qua `/.well-known/jwks.json` không cần gọi ngược về Identity Service, đồng thời kiểm tra mốc thu hồi phân tán trên Redis/Kafka để vô hiệu hóa phiên ngay khi khóa tài khoản hoặc đổi quyền.
- **Database-per-Service & Chống mất Sự kiện:** 7 cơ sở dữ liệu PostgreSQL 16 cô lập với khóa chính `uuid_generate_v7()`, giao tiếp qua Apache Kafka (KRaft), Transactional Outbox (`outbox_events`), xử lý trùng lặp idempotent (`@unique violationId` + `P2002`) và bộ đệm SQLite offline kèm dead-letter ở AI Worker.
- **Danh mục Quy tắc Động & Kế thừa 3 Tầng:** Bảng `SafetyRuleCatalog` đi kèm mảng `ruleConfigs[]` (`Site -> Zone -> Camera`), khung giờ ca trực, ràng buộc theo `ModelCapability` và đồng bộ nóng chọn lọc giữ nguyên chuỗi đếm vi phạm của các quy tắc không đổi.
- **AI Đa mô hình Dùng chung VRAM:** Cô lập trạng thái `_IsolatedBYTETracker` theo từng `cameraId` tách khỏi trọng số YOLO dùng chung trên VRAM, hỗ trợ Strategy Engine (`PPE_BODY_REGION`, `POLYGON_ROI`, `STANDALONE_EVENT`, `POSE_BEHAVIOR`) và phân mảnh (sharding) camera qua nhiều AI worker.
- **Bảo mật Nhiều lớp (Defense-in-Depth):** Bucket MinIO private dùng presigned URL, chống SSRF DNS pinning cho Webhook, RBAC fail-closed và giới hạn phạm vi API key, xác thực nguồn gốc gateway, che mật khẩu RTSP và bộ kiểm thử bảo mật tự động trong CI.

---

## Danh mục 11 Repositories

| Repository | Công nghệ | Vai trò chính |
| :--- | :--- | :--- |
| [`smart-ppe-infra`](https://github.com/smart-ppe-monitoring/smart-ppe-infra) | Docker, Traefik v3, Kafka, Postgres, Redis, MinIO | Điều phối hạ tầng, cấu hình gateway, script deploy & **ADRs** |
| [`fe-ppe`](https://github.com/smart-ppe-monitoring/fe-ppe) | Next.js 16, React 19, TypeScript, Tailwind v4 | Dashboard, studio camera trực tiếp, vẽ vùng cấm ROI & Design System |
| [`smart-ppe-ai-service`](https://github.com/smart-ppe-monitoring/smart-ppe-ai-service) | Python, FastAPI, YOLO11, ByteTrack | Suy luận video, theo dõi đối tượng, Strategy Engine & API streaming |
| [`smart-ppe-identity-service`](https://github.com/smart-ppe-monitoring/smart-ppe-identity-service) | Node.js, Express, Prisma | Auth, RS256 JWKS, 59 quyền RBAC, 2FA, nhật ký kiểm toán & cron |
| [`smart-ppe-site-service`](https://github.com/smart-ppe-monitoring/smart-ppe-site-service) | Node.js, Express, Prisma | Công trường, khu vực, polygon ROI, `SafetyRuleCatalog` & kế thừa 3 tầng |
| [`smart-ppe-camera-service`](https://github.com/smart-ppe-monitoring/smart-ppe-camera-service) | Node.js, Express, Prisma | Danh bạ camera, che mật khẩu RTSP & theo dõi sức khỏe luồng |
| [`smart-ppe-incident-service`](https://github.com/smart-ppe-monitoring/smart-ppe-incident-service) | Node.js, Express, Prisma | Vòng đời sự cố, thẩm duyệt True/False Alarm, bằng chứng & outbox |
| [`smart-ppe-media-service`](https://github.com/smart-ppe-monitoring/smart-ppe-media-service) | Node.js, Express, Prisma, Sharp | Presigned URL MinIO private, xử lý ảnh & dọn tệp mồ côi |
| [`smart-ppe-reporting-service`](https://github.com/smart-ppe-monitoring/smart-ppe-reporting-service) | Node.js, Express, Prisma | Thống kê động, xuất báo cáo CSV/Excel/PDF & AI Model Registry |
| [`smart-ppe-notification-service`](https://github.com/smart-ppe-monitoring/smart-ppe-notification-service) | Node.js, Express, Prisma, BullMQ | Kiến trúc Plugin kênh thông báo (SSE, Email, Zalo Bot, Webhook) & định tuyến |
| [`smart-ppe-shared-contracts`](https://github.com/smart-ppe-monitoring/smart-ppe-shared-contracts) | TypeScript, Zod | DTOs, mã lỗi, hằng số & helper dùng chung (`@smart-ppe/common`) |

---

## Quyết định Kiến trúc (ADRs)

Xem chi tiết bối cảnh và các đánh đổi kỹ thuật tại [`smart-ppe-infra/docs/adr/`](https://github.com/smart-ppe-monitoring/smart-ppe-infra/tree/develop/docs/adr):

- [ADR-001: Decentralized RS256 JWKS & Distributed Revocation](https://github.com/smart-ppe-monitoring/smart-ppe-infra/blob/develop/docs/adr/001-decentralized-rs256-jwks-and-revocation.md)
- [ADR-002: Database-per-Service & Transactional Outbox](https://github.com/smart-ppe-monitoring/smart-ppe-infra/blob/develop/docs/adr/002-database-per-service-and-transactional-outbox.md)
- [ADR-003: Data-Driven Safety Rule Catalog & 3-Tier Inheritance](https://github.com/smart-ppe-monitoring/smart-ppe-infra/blob/develop/docs/adr/003-data-driven-safety-rule-catalog-and-inheritance.md)
- [ADR-004: Shared-VRAM Multi-Model AI & Isolated ByteTrack](https://github.com/smart-ppe-monitoring/smart-ppe-infra/blob/develop/docs/adr/004-shared-vram-multi-model-ai-and-isolated-bytetrack.md)
- [ADR-005: Defense-in-Depth Security Hardening](https://github.com/smart-ppe-monitoring/smart-ppe-infra/blob/develop/docs/adr/005-defense-in-depth-security-hardening.md)
