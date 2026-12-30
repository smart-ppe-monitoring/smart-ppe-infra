# ADR-004: Shared-VRAM Multi-Model AI Pipeline & Isolated ByteTrack

> **Tóm tắt tiếng Việt:** Tách trạng thái theo dõi ByteTrack độc lập theo từng `cameraId` ra khỏi trọng số mô hình YOLO để nhiều camera dùng chung bộ nhớ VRAM, hỗ trợ chạy đa mô hình theo kiến trúc Strategy Engine, và phân mảnh camera qua nhiều AI worker bằng consistent hashing.

- **Status:** Accepted
- **Date:** 2026-12
- **Scope:** `smart-ppe-ai-service`, `smart-ppe-infra`

## Context

Ultralytics `model.track(persist=True)` binds mutable ByteTrack tracker state directly inside the `YOLO` model instance. Early versions therefore instantiated a separate `YOLO` object per camera in a pool, multiplying GPU VRAM and host RAM consumption by $N$ cameras. Furthermore, running specialized models together (e.g., PPE detection + Pose estimation for fall detection + Hazard detection) or scaling horizontally across multiple AI worker replicas risked duplicate processing of the same cameras.

## Decision

1. **Shared Model Weights + Per-Camera Isolated ByteTrack:**
   - Load each model weight file (`*.pt` / `*.onnx`) once into a shared inference registry per worker process.
   - Maintain an independent `_IsolatedBYTETracker` state instance keyed strictly by `cameraId` (with compatibility handling across Ultralytics internal ID iterator versions) so concurrent camera streams share VRAM without ever cross-contaminating track IDs.
2. **Multi-Model Strategy Rule Engine:**
   - Abstract detection evaluation behind pluggable rule strategies:
     - `PPE_BODY_REGION` (associates PPE items to `head`, `face`, `torso`, `hands`, `feet`, `full_body` regions using 1-to-1 matching and sentinel `-1` for untracked detections).
     - `POLYGON_ROI` (restricted area intrusion and zone occupancy limits).
     - `STANDALONE_EVENT` (independent hazards such as smoke/fire).
     - `POSE_BEHAVIOR` (behavioral rules such as fall detection).
   - Decouple display frame pacing (`target_fps`) from inference sampling (`ai_fps`) with cached overlays so live previews remain smooth under heavy GPU load.
   - Apply per-rule temporal confirmation windows (with delta capping across stream reconnects to prevent instant false positives) and per-rule cooldown deduplication.
3. **Deterministic Camera Worker Sharding:**
   - Assign active cameras across multiple AI worker replicas deterministically based on cluster membership so two or more replicas process disjoint camera sets and rebalance cleanly when workers join or leave.
4. **Closed-Loop Storage Layout:**
   - Separate MinIO storage buckets by lifecycle policy: `ppe-evidences` (violation snapshots), `ppe-models` (model weight artifacts), and `ppe-datasets` (retraining datasets).

## Consequences & Trade-offs

### Positive
- Near-constant VRAM footprint per model weight regardless of camera count attached to a worker.
- Zero track-ID bleeding between cameras while enabling multi-model rule evaluation on the same video frame pipeline.
- Horizontal scale-out ready via multi-worker camera sharding without duplicating Kafka violation events.

### Trade-offs & Mitigations
- **Global thread contention / batching:** Sharing a single model instance across threads requires careful inference locking; acceptable at moderate FPS per worker and extensible to dynamic batching as GPU utilization grows.
- **Rebalance cold-start:** When cluster membership changes during sharding, reassigned cameras reset their in-memory tracker and confirmation state; mitigated by graceful shutdown hooks and deterministic assignment.
- **Ultralytics API coupling:** Wrapping internal tracker hooks inside `_IsolatedBYTETracker` requires explicit regression tests when upgrading `ultralytics` versions.

## Implementation References

- `smart-ppe-ai-service`: `app/detection/tracker.py`, `app/detection/adapter.py`, `app/association/associator.py`, `app/rules/engine.py`, `app/rules/strategies/`, `app/rules/confirmation.py`, `app/live_engine.py`, `app/live_sync.py`.
- `smart-ppe-infra`: MinIO bucket provisioning & ILM policies (`ppe-evidences`, `ppe-models`, `ppe-datasets`).
