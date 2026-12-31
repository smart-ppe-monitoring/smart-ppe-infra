import http from "k6/http";
import { check, sleep } from "k6";
import { Counter, Rate, Trend } from "k6/metrics";
import {
  generateTraceId,
  loginOnce,
  resolveDemoCamera,
  checkTraceEcho,
} from "./lib/helpers.js";

const GATEWAY_URL = __ENV.GATEWAY_URL || "http://traefik:80";
const INCIDENT_URL = __ENV.INCIDENT_INTERNAL_URL || "http://incident-service:8893";
const DEMO_EMAIL = __ENV.K6_EMAIL || "admin@smart-ppe.local";
const DEMO_PASSWORD = __ENV.K6_PASSWORD || "";
const INTERNAL_TOKEN = __ENV.INTERNAL_SERVICE_TOKEN || "";
const GATEWAY_SECRET = __ENV.GATEWAY_INTERNAL_SECRET || "";
const RUN_ID = __ENV.K6_RUN_ID || `${Date.now()}`;

const incidentsCreated = new Counter("incidents_created_total");
const incidentsDeduplicated = new Counter("incidents_deduplicated_total");
const traceEchoRate = new Rate("trace_id_echoed_rate");
const ingestLatencyMs = new Trend("ingest_duration_ms", true);

export const options = {
  scenarios: {
    unique_ingestion: {
      executor: "constant-vus",
      exec: "sendUniqueViolation",
      vus: Number(__ENV.K6_UNIQUE_VUS || "5"),
      duration: __ENV.K6_UNIQUE_DURATION || "20s",
    },
    duplicate_burst: {
      executor: "per-vu-iterations",
      exec: "sendDuplicateBurst",
      vus: Number(__ENV.K6_DUP_VUS || "10"),
      iterations: 3,
      startTime: "5s",
      maxDuration: "20s",
    },
  },
  thresholds: {
    http_req_failed: ["rate<0.02"],
    http_req_duration: ["p(95)<500"],
    trace_id_echoed_rate: ["rate==1.0"],
  },
};

function buildPayload(camera, eventId, label) {
  return JSON.stringify({
    eventId,
    cameraId: camera.cameraId,
    cameraCode: camera.cameraCode,
    siteId: camera.siteId,
    timestamp: new Date().toISOString(),
    evidence: {
      snapshotUrl: `http://ppe-minio:9000/ppe-evidences/evidences/${camera.siteId}/${camera.cameraCode}/benchmark-k6-${RUN_ID}-${eventId}.jpg`,
      objectKey: `evidences/${camera.siteId}/${camera.cameraCode}/benchmark-k6-${RUN_ID}-${eventId}.jpg`,
      frameResolution: { width: 1280, height: 720 },
    },
    violations: [
      {
        violationType: "NO_HELMET",
        severity: "HIGH",
        description: `[benchmark-k6:${RUN_ID}] ${label}`,
        confidence: 0.91,
      },
    ],
    metadata: {
      benchmarkRunId: `benchmark-k6-${RUN_ID}`,
      model: "k6-synthetic",
    },
  });
}

function sendEvent(body, traceId, scenarioTag) {
  const headers = {
    "Content-Type": "application/json",
    "X-Trace-Id": traceId,
  };
  if (INTERNAL_TOKEN) headers["x-internal-service-token"] = INTERNAL_TOKEN;
  if (GATEWAY_SECRET) headers["x-gateway-secret"] = GATEWAY_SECRET;

  const res = http.post(
    `${INCIDENT_URL}/api/v1/integration/ai-vision/events`,
    body,
    { headers, tags: { scenario_kind: scenarioTag } },
  );

  ingestLatencyMs.add(res.timings.duration, { scenario_kind: scenarioTag });
  const traceMatched = checkTraceEcho(res, traceId, traceEchoRate);

  const ok = check(res, {
    "ingest status 201 or 200": (r) => r.status === 201 || r.status === 200,
    "trace id echoed": () => traceMatched,
  });

  if (ok) {
    const parsed = res.json();
    const isDup = parsed?.data?.deduplicated === true;
    if (isDup) {
      incidentsDeduplicated.add(1, { scenario_kind: scenarioTag });
    } else {
      incidentsCreated.add(1, { scenario_kind: scenarioTag });
    }
  }
}

export function setup() {
  if (!DEMO_PASSWORD) {
    throw new Error("K6_PASSWORD environment variable must be provided");
  }
  const accessToken = loginOnce(GATEWAY_URL, DEMO_EMAIL, DEMO_PASSWORD);
  const camera = resolveDemoCamera(GATEWAY_URL, accessToken);
  return {
    camera,
    duplicateEventId: `k6-dup-${RUN_ID}`,
  };
}

export function sendUniqueViolation(data) {
  const eventId = `k6-uniq-${RUN_ID}-v${__VU}-i${__ITER}`;
  const traceId = generateTraceId("k6-ing-u");
  sendEvent(buildPayload(data.camera, eventId, "unique"), traceId, "unique");
  sleep(0.2);
}

export function sendDuplicateBurst(data) {
  const traceId = generateTraceId("k6-ing-d");
  sendEvent(
    buildPayload(data.camera, data.duplicateEventId, "duplicate-burst"),
    traceId,
    "duplicate_burst",
  );
  sleep(0.05);
}
