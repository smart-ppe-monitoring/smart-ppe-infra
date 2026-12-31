import http from "k6/http";
import { check, sleep } from "k6";
import { Rate, Trend } from "k6/metrics";
import {
  generateTraceId,
  loginOnce,
  checkTraceEcho,
} from "./lib/helpers.js";

const BASE_URL = __ENV.GATEWAY_URL || "http://traefik:80";
const DEMO_EMAIL = __ENV.K6_EMAIL || "admin@smart-ppe.local";
const DEMO_PASSWORD = __ENV.K6_PASSWORD || "";
const SLEEP_S = Number(__ENV.K6_SLEEP_S || "0.35");

const traceEchoRate = new Rate("trace_id_echoed_rate");
const readLatencyMs = new Trend("read_endpoint_duration_ms", true);

export const options = {
  scenarios: {
    read_jwks_load: {
      executor: "ramping-vus",
      startVUs: 0,
      stages: [
        { duration: "10s", target: Number(__ENV.K6_STAGE1_VUS || "10") },
        { duration: "20s", target: Number(__ENV.K6_STAGE2_VUS || "25") },
        { duration: "15s", target: Number(__ENV.K6_MAX_VUS || "30") },
        { duration: "5s", target: 0 },
      ],
      gracefulRampDown: "5s",
    },
  },
  thresholds: {
    http_req_failed: ["rate<0.01"],
    http_req_duration: ["p(95)<250"],
    trace_id_echoed_rate: ["rate==1.0"],
  },
};

export function setup() {
  if (!DEMO_PASSWORD) {
    throw new Error("K6_PASSWORD environment variable must be provided");
  }
  const accessToken = loginOnce(BASE_URL, DEMO_EMAIL, DEMO_PASSWORD);
  return { accessToken };
}

export default function (data) {
  const endpoints = [
    { name: "incidents_list", path: "/api/v1/incidents?limit=20" },
    { name: "sites_list", path: "/api/v1/sites?limit=20" },
    { name: "stats_summary", path: "/api/v1/statistics/summary" },
  ];
  const target = endpoints[__ITER % endpoints.length];
  const traceId = generateTraceId("k6-read");

  const res = http.get(`${BASE_URL}${target.path}`, {
    headers: {
      Authorization: `Bearer ${data.accessToken}`,
      "X-Trace-Id": traceId,
    },
    tags: { endpoint: target.name },
  });

  readLatencyMs.add(res.timings.duration, { endpoint: target.name });
  const traceMatched = checkTraceEcho(res, traceId, traceEchoRate);

  check(res, {
    "status is 200": (r) => r.status === 200,
    "trace id echoed": () => traceMatched,
  });

  sleep(SLEEP_S);
}
