# Hướng dẫn Deploy Backend Smart PPE Monitoring lên Azure VM

Tài liệu này dùng bộ cấu hình production đã chuẩn bị sẵn cho:
- **Backend API Gateway (Azure VM)**: `https://smart-ppe-api.eastasia.cloudapp.azure.com`
- **Frontend (Vercel tạm thời)**: `https://fe-ppe.vercel.app`

---

## 1. Các file vừa tạo trong `smart-ppe-infra`

| File | Mục đích |
| :--- | :--- |
| [docker-compose.prod.yml](docker-compose.prod.yml) | Chạy full stack production (PostgreSQL, Redis, Kafka KRaft, MinIO, Traefik HTTPS, 7 Node microservices, AI service). Không mở port DB/Redis/Kafka/Dashboard ra Internet. |
| [.env.prod.example](.env.prod.example) | Mẫu biến môi trường production (đã điền sẵn domain Azure + Vercel tạm). |
| [traefik/traefik.prod.yml.tmpl](traefik/traefik.prod.yml.tmpl) | Cấu hình tĩnh Traefik v3 (tự động redirect HTTP `:80` → HTTPS `:443`, xin SSL Let's Encrypt, tắt insecure dashboard). |
| [traefik/dynamic.prod.yml.tmpl](traefik/dynamic.prod.yml.tmpl) | Routing HTTPS cho 7 Node services + AI Live Stream (`/api/live/*`, `/api/upload`, `/studio/api/*`) + MinIO presigned images (`/ppe-evidences/*`) + CORS (upload trực tiếp & Vercel). |
| [scripts/deploy-vm.sh](scripts/deploy-vm.sh) | Script tự động cài Docker, tạo Swap 4 GB, clone/pull 9 repo, sinh secret & RSA keys, migrate 7 DBs và build toàn bộ container. |

---

## 2. Chạy lần đầu trên Azure Ubuntu VM

SSH vào VM Azure vừa tạo:

```bash
ssh -i <duong-dan-key.pem> azureuser@smart-ppe-api.eastasia.cloudapp.azure.com
```

### Bước A: Tạo thư mục workspace và clone `smart-ppe-infra`

```bash
mkdir -p ~/smart-ppe && cd ~/smart-ppe
git clone -b develop https://github.com/smart-ppe-monitoring/smart-ppe-infra.git
cd smart-ppe-infra
```

### Bước B: Chạy lần 1 để tự sinh `.env.prod` với secrets ngẫu nhiên

```bash
bash scripts/deploy-vm.sh
```

Ở lần chạy đầu tiên này, script sẽ cài Docker + Swap 4 GB, clone đủ 9 repo anh em, tạo `.env.prod` (với toàn bộ mật khẩu/secret >= 32 ký tự tự sinh) rồi dừng lại để bạn điền email Let's Encrypt.

### Bước C: Điền email thật vào `.env.prod` và deploy toàn hệ thống

Mở `.env.prod` bằng `nano`:

```bash
nano .env.prod
```

Sửa dòng `LETSENCRYPT_EMAIL=your-real-email@gmail.com` thành email thật của bạn (bắt buộc để Let's Encrypt cấp SSL), lưu lại (`Ctrl+O`, `Enter`, `Ctrl+X`), rồi chạy lại:

```bash
bash scripts/deploy-vm.sh --skip-pull
```

> Lưu ý: Nếu user hiện tại chưa nhận group `docker`, script tự dùng `sudo docker`. Quá trình build 8 images lần đầu (đặc biệt `smart-ppe-ai-service` cài PyTorch/YOLO) mất khoảng 5–10 phút.

---

## 3. Seed dữ liệu Admin/RBAC & Reporting lần đầu (chỉ chạy 1 lần)

Do cơ chế bảo mật `SEC-12` chặn `seed.ts` của `identity-service` khi `NODE_ENV=production`, sau khi toàn bộ container đã chạy khỏe, chạy lệnh sau **1 lần duy nhất** để tạo role, permission và tài khoản Admin mặc định (lưu ý `reporting-service` đã được `deploy-vm.sh` tự động seed sẵn, vẫn có thể chạy lại idempotent):

```bash
docker compose --env-file .env.prod -f docker-compose.prod.yml exec -e NODE_ENV=development identity-service ./node_modules/.bin/tsx prisma/seed.ts
docker compose --env-file .env.prod -f docker-compose.prod.yml exec reporting-service ./node_modules/.bin/tsx prisma/seed.ts
```

> Ngay sau khi đăng nhập lần đầu trên Frontend, hãy đổi mật khẩu Admin mặc định.

---

## 4. Cấu hình Frontend (`fe-ppe`) trên Vercel

Trong **Vercel → Project Settings → Environment Variables**, thêm:

```env
NEXT_PUBLIC_API_BASE_URL=https://fe-ppe.vercel.app/api/v1
NEXT_PUBLIC_APP_URL=https://fe-ppe.vercel.app
API_PROXY_URL=https://smart-ppe-api.eastasia.cloudapp.azure.com
AI_ENGINE_URL=https://smart-ppe-api.eastasia.cloudapp.azure.com
AI_SANDBOX_URL=https://smart-ppe-api.eastasia.cloudapp.azure.com
TRAEFIK_PING_URL=https://smart-ppe-api.eastasia.cloudapp.azure.com/api/v1/health
MINIO_HEALTH_URL=https://smart-ppe-api.eastasia.cloudapp.azure.com/minio/health/live
```

> Lưu ý: Traefik đã bật CORS cho domain Vercel và mở `POST /api/upload`, `/studio/api/*` + `LIVE_ALLOW_HTTP_STREAMS=true` (hỗ trợ link `.mp4` HTTPS công khai như Cloudflare R2). Khi FE upload video `.mp4` > 4.5 MB (giới hạn Vercel Serverless Function), FE nên upload trực tiếp tới `https://smart-ppe-api.eastasia.cloudapp.azure.com/api/upload` (hoặc truyền link R2 `.mp4` công khai vào `/api/live/start`).

Sau khi deploy Vercel xong, nếu URL thật của Vercel khác `https://fe-ppe.vercel.app` (VD: `https://fe-ppe-abc123.vercel.app`):
1. Sửa `FRONTEND_URL`, `APP_URL`, `ALLOWED_ORIGINS`, `GOOGLE_OAUTH_ALLOWED_REDIRECT_URIS` trong `.env.prod` trên Azure VM.
2. Nếu lưu lượng đi qua CDN/Proxy tin cậy hoặc Vercel Edge Rewrites (`/api/v1/*`) và cần giữ nguyên IP client thật thay cho IP egress của proxy, khai báo thêm danh sách IP/CIDR phân cách bởi dấu phẩy vào `TRUSTED_PROXY_IPS` (kèm `TRUST_PROXY=loopback,linklocal,uniquelocal`) trong `.env.prod`. Không mở tin cậy toàn bộ Internet để tránh giả mạo `X-Forwarded-For`.
3. Chạy lại `bash scripts/deploy-vm.sh --skip-pull` để cập nhật cấu hình Traefik (`forwardedHeaders.trustedIPs`, `ipStrategy.excludedIPs`) và các microservices.

> Ghi chú nâng cấp `.env.prod` từ bản cũ: nếu tệp `.env.prod` trên Azure VM có các khóa `LIVE_*` bị khai báo trùng dòng ở cuối tệp, hãy dọn bớt các dòng lặp để tránh ghi đè cấu hình ngoài ý muốn.

---

## 5. Khi sau này mua Domain riêng hoặc cập nhật code

- **Cập nhật code mới từ nhánh `develop`**:
  ```bash
  cd ~/smart-ppe/smart-ppe-infra
  git pull origin develop
  bash scripts/deploy-vm.sh
  ```
- **Gắn Domain riêng sau này**:
  1. Trỏ DNS `A` record của subdomain (VD `api.yourdomain.com`) về Static Public IP của Azure VM.
  2. Cập nhật `API_DOMAIN`, `FRONTEND_URL`, `APP_URL`, `ALLOWED_ORIGINS`, `GOOGLE_OAUTH_ALLOWED_REDIRECT_URIS`, `PPE_MINIO_PUBLIC_ENDPOINT` trong `.env.prod`.
  3. Chạy `bash scripts/deploy-vm.sh --skip-pull` — Traefik sẽ tự xin SSL mới cho domain mới.

---

## 6. CI/CD tự động qua GitHub Actions

- **Nhánh kích hoạt Production**:
  - **10 repositories Backend / AI / Contracts / Infra** (`smart-ppe-*`): push vào nhánh `develop` tự động chạy CI (typecheck, build, unit/regression tests), nếu đạt sẽ deploy riêng đúng service vừa thay đổi lên Azure VM qua SSH bằng `scripts/deploy-service.sh` (khóa `flock` chống đụng độ khi push nhiều repo cùng lúc).
  - **Frontend (`fe-ppe`)**: CI chạy trên cả `main` và `develop`; Vercel tự động deploy Production khi push/merge vào nhánh `main`.
- **Cấu hình GitHub Organization Secrets (chỉ 1 lần cho cả tổ chức `smart-ppe-monitoring`)**:
  Vào **GitHub Organization Settings → Secrets and variables → Actions** (`https://github.com/organizations/smart-ppe-monitoring/settings/secrets/actions`), chọn repository access **All repositories** và thêm:
  - `AZURE_VM_HOST`: `smart-ppe-api.eastasia.cloudapp.azure.com`
  - `AZURE_VM_USER`: `azureuser`
  - `AZURE_VM_SSH_KEY`: nội dung tệp private key SSH (`*.pem`) dùng đăng nhập VM
  - `AZURE_VM_SSH_KNOWN_HOSTS` *(tùy chọn khuyến nghị)*: cặp khóa host công khai (`ssh-ed25519` / `ssh-rsa`) để ghim khóa máy chủ khi kết nối SSH
- **Deploy thủ công 1-click trên GitHub**:
  Vào `smart-ppe-infra` → tab **Actions** → workflow **CI/CD** → **Run workflow**, chọn `target` (`infra`, `all`, hoặc tên 1 microservice bất kỳ).

---

## 7. Giám sát Production (Prometheus & Grafana nhẹ)

- **Nguyên tắc bảo mật**:
  - `ppe-prometheus` và toàn bộ endpoint `/metrics` (bao gồm Traefik `:8082`, 7 Node services và `ai-service:8000`) **chỉ chạy nội bộ** trong Docker network `ppe_infra_net` — KHÔNG mở port ra Internet.
  - `ppe-grafana` chỉ bind `127.0.0.1:3001` trên Azure VM (đã tắt đăng ký và truy cập ẩn danh, mật khẩu `GRAFANA_ADMIN_PASSWORD` tự sinh trong `.env.prod`).
- **Truy cập Grafana qua SSH tunnel**:
  ```bash
  ssh -L 3001:127.0.0.1:3001 -i <duong-dan-key.pem> azureuser@smart-ppe-api.eastasia.cloudapp.azure.com
  ```
  Sau đó mở trình duyệt tại `http://localhost:3001` để xem 2 dashboard đã nạp sẵn (*Smart PPE — System Overview & HTTP RED* và *Smart PPE — Event Pipeline, Outbox & AI Vision*).
- **Tùy chọn mở tạm route HTTPS `/grafana` khi demo**: chỉ bật khi thực sự cần, đặt `GRAFANA_ROOT_URL=https://smart-ppe-api.eastasia.cloudapp.azure.com/grafana` và `GRAFANA_SERVE_FROM_SUB_PATH=true`, gắn router Traefik có middleware `security-headers` + `admin-ops-ratelimit`, và tắt lại sau buổi demo.
