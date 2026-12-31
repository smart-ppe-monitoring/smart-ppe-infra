import http from "k6/http";
import { check } from "k6";

export function generateTraceId(prefix = "k6") {
  const ts = Date.now().toString(16);
  const rand = Math.floor(Math.random() * 0xffffffff)
    .toString(16)
    .padStart(8, "0");
  const vu = typeof __VU !== "undefined" ? __VU : 0;
  const iter = typeof __ITER !== "undefined" ? __ITER : 0;
  return `${prefix}-${ts}-${vu}-${iter}-${rand}`;
}

export function loginOnce(baseUrl, email, password) {
  const url = `${baseUrl.replace(/\/+$/, "")}/api/v1/auth/login`;
  const payload = JSON.stringify({ email, password });
  const res = http.post(url, payload, {
    headers: {
      "Content-Type": "application/json",
      "X-Trace-Id": generateTraceId("k6-login"),
    },
    tags: { endpoint: "auth_login" },
  });

  const ok = check(res, {
    "setup login status 200": (r) => r.status === 200,
  });
  if (!ok) {
    throw new Error(`Setup login failed (status=${res.status}): ${res.body}`);
  }

  const body = res.json();
  const token =
    body?.data?.accessToken || body?.accessToken || body?.data?.token;
  if (!token) {
    throw new Error("Setup login did not return accessToken");
  }
  return token;
}

export function resolveDemoCamera(baseUrl, accessToken) {
  const url = `${baseUrl.replace(/\/+$/, "")}/api/v1/cameras?limit=5`;
  const res = http.get(url, {
    headers: {
      Authorization: `Bearer ${accessToken}`,
      "X-Trace-Id": generateTraceId("k6-setup-cam"),
    },
    tags: { endpoint: "setup_cameras" },
  });

  if (res.status !== 200) {
    throw new Error(`Setup camera discovery failed (status=${res.status})`);
  }

  const body = res.json();
  const rows = Array.isArray(body?.data)
    ? body.data
    : Array.isArray(body?.data?.items)
      ? body.data.items
      : [];
  if (rows.length === 0) {
    throw new Error("No cameras found in local database for ingestion benchmark");
  }
  const cam = rows[0];
  return {
    cameraId: cam.id,
    cameraCode: cam.code,
    siteId: cam.siteId,
  };
}

export function checkTraceEcho(res, sentTraceId, traceRateMetric) {
  const echoed =
    res.headers["X-Trace-Id"] ||
    res.headers["x-trace-id"] ||
    res.headers["X-Request-Id"] ||
    res.headers["x-request-id"];
  const matched = echoed === sentTraceId;
  if (traceRateMetric) {
    traceRateMetric.add(matched);
  }
  return matched;
}
