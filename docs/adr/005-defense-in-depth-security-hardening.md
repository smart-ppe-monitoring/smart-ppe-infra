# ADR-005: Defense-in-Depth Security Hardening (OWASP Top 10:2025 & API:2023)

> **Tóm tắt tiếng Việt:** Áp dụng phòng thủ nhiều lớp từ biên mạng (Traefik Origin Secret, CSP), tầng dịch vụ (fail-closed RBAC, khóa SSRF bằng DNS pinning, chống BOLA/IDOR, xác thực nội bộ M2M) đến tầng lưu trữ (MinIO bucket riêng tư + Presigned URL, ẩn thông tin đăng nhập RTSP, loại bỏ khóa riêng khỏi Docker image).

- **Status:** Accepted
- **Date:** 2026-12
- **Scope:** All 11 repositories

## Context

Smart PPE Monitoring handles sensitive industrial site video feeds, employee identities, safety compliance records, user-configured camera URLs, and outbound webhooks. A single-layer perimeter defense is insufficient against SSRF, broken object-level authorization (BOLA/IDOR), credential leakage, privilege escalation, or storage tampering.

## Decision

We enforce layered controls aligned with OWASP Top 10:2025 and OWASP API Security Top 10 (2023):

1. **Edge & Gateway Origin Verification:**
   - Traefik v3 terminates TLS, injects `X-Gateway-Secret`, applies rate limits, and blocks external access to `/internal/*`, `/api/docs` (in production), and `/integration/ai-vision/*`.
   - Every Node.js service mounts `requireGatewayOrigin` on public `/api/v1` prefixes while isolating M2M `*InternalRouter` routes behind `requireInternalServiceToken` (`timingSafeEqual` SHA-256 comparison) and internal rate limits.
   - `TRUST_PROXY` is pinned to `1` hop so clients cannot spoof `X-Forwarded-For` to bypass rate limits or maintenance IP allowlists.
2. **Private Object Storage & Presigned Access:**
   - All MinIO buckets (`ppe-evidences`, `ppe-models`, `ppe-datasets`) run with anonymous public access disabled (`private`).
   - Browsers access evidence images, videos, and avatars exclusively via short-lived presigned URLs issued after authorization checks.
   - Upload flows validate file sizes, container magic bytes (for video/image uploads), and user/site-prefixed `storageKey` patterns to prevent path traversal, XSS via disguised HTML uploads, and cross-tenant evidence substitution.
3. **SSRF Protection with Socket DNS Pinning:**
   - Outbound webhooks in `smart-ppe-notification-service` resolve DNS once, block private/loopback/link-local IPv4 & IPv6 ranges (including Teredo/benchmarking `2001::/23`), and pin the TCP socket to the validated IP to defeat TOCTOU DNS rebinding.
   - Video ingestion in `smart-ppe-ai-service` separates RTSP allowlists from HTTP(S) allowlists and blocks internal hosts (`localhost`, loopback, unapproved RFC1918 targets) except explicit trusted internal media endpoints.
4. **Least-Privilege Auth, Anti-Escalation & Input Limits:**
   - Strict role hierarchy guards and RBAC subset validation prevent non-admins from creating `ADMIN` users or self-escalating permissions.
   - 2FA TOTP verification enforces account lockout (`423`) after 5 failed attempts; passwords are capped at 128 characters to avoid bcrypt event-loop starvation.
   - RTSP credentials are masked (`rtsp://user:***@host`) in all API responses, logs, and exceptions.
   - Report downloads, evidence integrity checks, and user queries enforce fail-closed site/owner scoping (anti-BOLA/IDOR) and strip sensitive metadata (`failedLoginAttempts`, `lockedUntil`) for non-admins.
5. **Container & Frontend Hygiene:**
   - RSA private keys (`keys/`, `*.pem`) are excluded from Docker contexts via `.dockerignore`.
   - Containers execute as non-root users (`appuser` UID 1000 in AI service), and PostgreSQL/Redis bind strictly to `127.0.0.1` in Docker Compose.
   - Frontend (`fe-ppe`) uses HttpOnly cookies, BFF proxies, DOMPurify sanitization, and hardened HTTP security headers (HSTS, `frame-ancestors`, Referrer-Policy, CSP — Grade B+ on MDN HTTP Observatory).

## Consequences & Trade-offs

### Positive
- Multiple independent barriers reduce the blast radius of any single misconfiguration or vulnerability.
- Automated security regression test suites run continuously in GitHub Actions across services.

### Trade-offs & Mitigations
- **Operational strictness:** Private MinIO buckets and `X-Gateway-Secret` require keeping generated Traefik configs and env variables synchronized (`scripts/sync-traefik-config.js`).
- **CSP vs. static caching trade-off:** `fe-ppe` currently retains `'unsafe-inline'` in `script-src` to preserve Next.js `cacheComponents` / partial prefetching and pre-paint theme initialization; migrating to per-request nonce/SRI CSP is tracked as a future enhancement.

## Implementation References

- `smart-ppe-infra`: `traefik/dynamic*.yml.tmpl`, `scripts/sync-traefik-config.js`, `minio-init` private policies.
- `smart-ppe-shared-contracts`: `src/helpers/url.helper.ts`, `maintenance-guard.helper.ts`, `token-revocation.helper.ts`.
- `smart-ppe-identity-service`: RBAC hierarchy guards, TOTP lockout, Tombstone soft-delete, `requireGatewayOrigin`.
- `smart-ppe-notification-service`: DNS-pinned webhook fetcher (`createPinnedFetcher`).
- `smart-ppe-incident-service`: `storageKeySchema` prefix check, site-scoped evidence downloads, fail-close assignment checks.
- `smart-ppe-ai-service`: `mask_credentials`, magic-byte upload checks, non-root `Dockerfile`, `SEC-*` regression tests.
- `fe-ppe`: `src/config/security.ts`, `next.config.ts`, `proxy.ts`.
