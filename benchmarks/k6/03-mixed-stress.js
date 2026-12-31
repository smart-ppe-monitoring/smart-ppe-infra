import http from "k6/http";
import { check, sleep } from "k6";
import { Counter, Rate } from "k6/metrics";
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

const traceEchoRate = new Rate("trace_id_echoed_rate");
const rateLimitedCount = new Counter("rate_limited_429_total");

export const options = {
  scenarios: {
    mixed_reads_80pct: {
      executor: "ramping-vus",
      exec: "readTraffic",
      startVUs: 0,
      stages: [
        { duration: "10s", target: 12 },
        { duration: "20s", target: 24 },
        { duration: "15s", target: 32 },
        { duration: "5s", target: 0 },
      ],
    },
    mixed_ingestion_20pct: {
      executor: "ramping-vus",
      exec: "ingestTraffic",
      startVUs: 0,
      stages: [
        { duration: "10s", target: 3 },
        { duration: "20s", target: 6 },
        { duration: "15s", target: 8 },
        { duration: "5s", target: 0 },
      ],
    },
  },
  thresholds: {
    http_req_duration: ["p(95)<500"],
    "http_req_failed{kind:read}": ["rate<0.02"],
    "http_req_failed{kind:ingest}": ["rate<0.02"],
    trace_id_echoed_rate: ["rate==1.0"],
  },
};

export function setup() {
  if (!DEMO_PASSWORD) {
    throw new Error("K6_PASSWORD environment variable must be provided");
  }
  const accessToken = loginOnce(GATEWAY_URL, DEMO_EMAIL, DEMO_PASSWORD);
  const camera = resolveDemoCamera(GATEWAY_URL, accessToken);
  return { accessToken, camera };
}

export function readTraffic(data) {
  const paths = [
    "/api/v1/incidents?limit=20",
    "/api/v1/sites?limit=20",
    "/api/v1/statistics/summary",
  ];
  const path = paths[__ITER % paths.length];
  const traceId = generateTraceId("k6-mix-r");

  const res = http.get(`${GATEWAY_URL}${path}`, {
    headers: {
      Authorization: `Bearer ${data.accessToken}`,
      "X-Trace-Id": traceId,
    },
    tags: { kind: "read" },
  });

  if (res.status === 429) rateLimitedCount.add(1, { kind: "read" });
  checkTraceEcho(res, traceId, traceEchoRate);
  check(res, { "read 200": (r) => r.status === 200 });
  sleep(0.35);
}

export function ingestTraffic(data) {
  const eventId = `k6-mix-${RUN_ID}-v${__VU}-i${__ITER}`;
  const traceId = generateTraceId("k6-mix-i");
  const headers = {
    "Content-Type": "application/json",
    "X-Trace-Id": traceId,
  };
  if (INTERNAL_TOKEN) headers["x-internal-service-token"] = INTERNAL_TOKEN;
  if (GATEWAY_SECRET) headers["x-gateway-secret"] = GATEWAY_SECRET;

  const body = JSON.stringify({
    eventId,
    cameraId: data.camera.cameraId,
    cameraCode: data.camera.cameraCode,
    siteId: data.camera.siteId,
    timestamp: new Date().toISOString(),
    evidence: {
      snapshotUrl: `http://ppe-minio:9000/ppe-evidences/evidences/${data.camera.siteId}/${data.camera.cameraCode}/benchmark-k6-${RUN_ID}-${eventId}.jpg`,
      objectKey: `evidences/${data.camera.siteId}/${data.camera.cameraCode}/benchmark-k6-${RUN_ID}-${eventId}.jpg`,
      frameResolution: { width: 1280, height: 720 },
    },
    violations: [
      {
        violationType: "NO_VEST",
        severity: "MEDIUM",
        description: `[benchmark-k6:${RUN_ID}] mixed-stress`,
        confidence: 0.87,
      },
    ],
    metadata: {
      benchmarkRunId: `benchmark-k6-${RUN_ID}`,
      model: "k6-synthetic",
    },
  });

  const res = http.post(
    `${INCIDENT_URL}/api/v1/integration/ai-vision/events`,
    body,
    { headers, tags: { kind: "ingest" } },
  );

  if (res.status === 429) rateLimitedCount.add(1, { kind: "ingest" });
  checkTraceEcho(res, traceId, traceEchoRate);
  check(res, { "ingest 200/201": (r) => r.status === 200 || r.status === 201 });
  sleep(0.4);
}
