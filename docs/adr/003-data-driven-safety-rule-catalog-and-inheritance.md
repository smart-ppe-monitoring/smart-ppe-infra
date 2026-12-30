# ADR-003: Data-Driven Safety Rule Catalog & 3-Tier Policy Inheritance

> **Tóm tắt tiếng Việt:** Chuyển đổi từ các cột/enum cứng (`helmet`, `vest`, `restricted_area`) sang danh mục quy tắc động (`SafetyRuleCatalog`), mảng `ruleConfigs[]` kế thừa 3 tầng (`Site -> Zone -> Camera`), ràng buộc khả năng theo `ModelCapability` và đồng bộ nóng (selective hot-reload) qua Kafka/Redis.

- **Status:** Accepted
- **Date:** 2026-12
- **Scope:** `smart-ppe-shared-contracts`, `smart-ppe-site-service`, `smart-ppe-reporting-service`, `smart-ppe-incident-service`, `smart-ppe-ai-service`, `fe-ppe`

## Context

Earlier iterations hardcoded exactly three safety rules across the entire stack: flat Prisma columns (`enableNoHelmet`, `enableNoVest`, `enableRestrictedArea`), fixed confirmation timer fields, closed Zod/Pydantic enums, Python `if/else` rule branches, and ten separate frontend label/icon maps. Adding a single newly trained PPE class (e.g., gloves, goggles, boots, harness) or a non-PPE rule (e.g., people count limit, smoke/fire, fall detection) required synchronized schema migrations and code edits across 8+ repositories.

## Decision

1. **Hybrid Data Model (`RuleCategory` + Dynamic Catalog):**
   - Keep a small fixed enum for broad rule families: `PPE`, `ZONE`, `HAZARD`, `BEHAVIOR`.
   - Store specific rule definitions dynamically in `safety_rule_catalog` owned by `smart-ppe-site-service` (the single source of truth), including `code`, multilingual display names, Lucide `icon`, `colorHex`, `defaultSeverity`, `alertTemplateVi`, `aiStrategyType`, `aiRuleMetadata`, `defaultParams`, and `isArchived` (soft-archive to preserve historical reporting).
   - Startup idempotent seeding guarantees the 7 baseline catalog rules exist (`NO_HELMET`, `NO_VEST`, `RESTRICTED_AREA` enabled by default; `NO_GLOVES`, `NO_GOGGLES`, `NO_BOOTS`, `NO_HARNESS` disabled until supported by a deployed model).
2. **Array-Based `ruleConfigs[]` with 3-Tier Inheritance:**
   - Replace flat boolean/duration toggles with normalized `ruleConfigs[]` entries supporting per-rule `enabled`, `confirmationSeconds`, `cooldownSeconds`, `minConfidence`, `severityOverride`, `schedules[]` (shift/timezone windows), and `extraParams`.
   - Effective camera policies resolve deterministically via `Catalog Default -> Site Default -> Zone Override -> Camera Override`.
   - Legacy flat fields remain dual-read/dual-written temporarily for backward compatibility during rolling upgrades.
3. **AI Model Capability Gating:**
   - `smart-ppe-reporting-service` stores `capabilities` (`supportedClasses[]`, `supportedRuleCodes[]`) on each `AiModelVersion`.
   - Both API resolution and the frontend toggle UI disable or clearly flag rules unsupported by the assigned model version, preventing silent misconfiguration.
4. **Selective Hot-Reload Propagation:**
   - Catalog and policy edits emit `ppe.catalog.updated`, `ppe.rules.updated`, and `ppe.ai_model.deployed` via Kafka/Redis (with HTTP pull fallback on startup).
   - The AI worker updates only affected cameras and resets confirmation timers strictly for modified `ruleCode` values, preserving active violation streaks for unchanged rules.
5. **Dynamic Reporting & Unified Frontend Provider:**
   - `smart-ppe-incident-service` validates dynamic rule codes with regex (`RULE_CODE_REGEX`) and records `ruleCategory`, `zoneId`, `violationCodes[]`, and `modelVersionId`.
   - `smart-ppe-reporting-service` aggregates dynamic `breakdown[]` series instead of bucketing unknown codes into `"OTHER"`, and `fe-ppe` centralizes metadata rendering through `RuleCatalogProvider`.

## Consequences & Trade-offs

### Positive
- Adding a new PPE class or behavioral rule becomes a catalog/model configuration operation instead of a cross-repo migration.
- Zone-level overrides model real industrial sites (e.g., welding bays requiring goggles and gloves vs. office walkways).
- Historical compliance reports remain accurate when rules are retired (`isArchived: true`).

### Trade-offs & Mitigations
- **Schema flexibility vs. static typing:** JSONB `ruleConfigs[]` and `defaultParams` shift some validation from PostgreSQL columns to Zod/Pydantic schemas; mitigated by strict shared validation contracts and regex-checked rule codes.
- **Eventual sync lag:** If Redis Pub/Sub drops momentarily, workers fall back to periodic HTTP pull synchronization from `smart-ppe-site-service`.

## Implementation References

- `smart-ppe-shared-contracts`: `src/constants/rule-catalog.constant.ts`, `kafka-event.schema.ts`.
- `smart-ppe-site-service`: `SafetyRuleCatalog`, `ZoneSafetyConfig`, `RuleCatalogRepository.ensureDefaultCatalogSeeded()`, `rule-config.helper.ts`.
- `smart-ppe-reporting-service`: `AiModelVersion.capabilities`, dynamic `breakdown[]` statistics, CSV/Excel/PDF engines.
- `smart-ppe-incident-service`: `violationCodeSchema`, `violationCodes[]`, `ruleCategory`, `modelVersionId`.
- `smart-ppe-ai-service`: `app/rules/catalog.py`, `app/rules/schedule.py`, `app/events/hot_reload_subscriber.py`.
- `fe-ppe`: `RuleCatalogProvider`, `RuleCatalogManager` (`/system?tab=catalog`), `RuleConfigEditorList`, `ZoneSafetyConfigModal`.
