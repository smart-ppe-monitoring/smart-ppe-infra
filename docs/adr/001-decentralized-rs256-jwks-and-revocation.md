# ADR-001: Decentralized RS256 JWKS Authentication & Distributed Revocation

> **Tóm tắt tiếng Việt:** Sử dụng chữ ký bất đối xứng RS256 và điểm cuối công khai JWKS (`/.well-known/jwks.json`) để các dịch vụ vệ tinh tự xác thực token offline không cần gọi ngược về Identity Service, đồng thời vẫn hỗ trợ thu hồi phiên tức thì qua Redis/Kafka khi khóa tài khoản hoặc đổi quyền.

- **Status:** Accepted
- **Date:** 2026-12
- **Scope:** `smart-ppe-identity-service`, all 6 Node.js satellite services, `smart-ppe-ai-service`, `smart-ppe-shared-contracts`

## Context

In a multi-service architecture behind a single API gateway, verifying every incoming HTTP request by calling the Identity Service (`POST /auth/introspect`) creates three systemic problems:
1. **Latency amplification:** Every API call pays an extra network hop and serialization round-trip.
2. **Single point of failure (SPOF):** A transient slowdown or restart of the Identity Service stalls the entire platform.
3. **Symmetric secret blast radius:** Sharing an HS256 secret across all services allows any compromised satellite service to forge admin tokens.

At the same time, stateless JWTs alone introduce a security gap: if an administrator disables a compromised user account or changes role permissions, an already-issued 15-minute access token remains valid until expiry.

## Decision

1. **Asymmetric RS256 Signing (No HS256 Fallback):**
   - Only `smart-ppe-identity-service` holds the RSA 2048-bit private key to sign access tokens (`15m` TTL) containing `sub`, `role`, `permissions[]`, `siteId`/`siteIds`, `purpose: "ACCESS"`, and `mustChangePassword`.
   - All fallback branches to symmetric HS256 signing/verification are permanently removed across all services.
2. **RFC 7517 JWKS Offline Verification:**
   - Identity Service exposes `/.well-known/jwks.json`.
   - All 6 Node.js satellite services and the Python AI service verify JWT signatures locally in memory via `verifyJwtLocally` (using cached public key / JWKS) with zero synchronous HTTP dependency on Identity Service.
3. **Distributed Instant Revocation via Redis & Kafka:**
   - Identity Service publishes revocation timestamps (`auth:revoked_before:{userId}` and `auth:role_revoked_before:{roleId}`) to Redis and emits `ppe.auth.revocation_event` on Kafka whenever a user is deactivated, soft-deleted, logged out of all sessions, or has role permissions modified.
   - Satellite middleware checks `token.iat < revokedBefore` and immediately rejects stale tokens with `401 TOKEN_REVOKED`, failing open only if Redis is temporarily unreachable to preserve availability.
4. **Strict Token Purpose & Scoping Isolation:**
   - Temporary 2FA verification tokens (`purpose: "2FA_VERIFICATION"`) are rejected by all resource endpoints.
   - `mustChangePassword: true` tokens are restricted strictly to password update routes.
   - API keys never inherit implicit `ADMIN` bypass; permissions are strictly intersected with `apiKey.permissions`.

## Consequences & Trade-offs

### Positive
- Sub-millisecond local JWT verification with no Identity Service bottleneck.
- Compromising a satellite service cannot forge JWTs because satellites hold only the public key.
- Near-instant access revocation closes the classic stateless JWT security window.

### Trade-offs & Mitigations
- **Token payload size:** Embedding `permissions[]` increases header size; mitigated by keeping permission codes compact and scoping refresh tokens to opaque rotating records in PostgreSQL.
- **Operational key handling:** Private keys must be excluded from Docker build contexts (`.dockerignore`) and rotated carefully; public keys are distributed through JWKS and runtime env/mounts.
- **Fail-open Redis edge case:** If Redis goes completely down, revocation checks degrade gracefully to the 15-minute access token TTL rather than triggering a platform-wide outage.

## Implementation References

- `smart-ppe-identity-service`: JWKS endpoint (`/.well-known/jwks.json`), RS256 signer, refresh token rotation with reuse detection, `TokenRevocationService`.
- `smart-ppe-shared-contracts`: `token-revocation.helper.ts`, JWT payload types and error codes synced across satellites.
- Satellite services (`site`, `camera`, `incident`, `media`, `reporting`, `notification`): `verifyJwtLocally` and `auth.middleware.ts`.
- `smart-ppe-ai-service`: `app/auth.py` (JWKS PEM caching + fail-open Redis revocation check).
