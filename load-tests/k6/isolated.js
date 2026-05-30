import http from 'k6/http';
import { check, group, sleep } from 'k6';

const service = __ENV.SERVICE || 'go';
const scenario = __ENV.SCENARIO || 'plaintext';
const baseUrl = __ENV.BASE_URL || `http://nginx:8080/${service}`;
const duration = __ENV.DURATION || '2m';
const vus = parseInt(__ENV.VUS || '50', 10);

export const options = {
  vus,
  duration,
  thresholds: {
    http_req_failed: ['rate<0.05'],
  },
};

const endpointsByScenario = {
  plaintext: [{ method: 'GET', path: '/plaintext' }],
  json: [{ method: 'GET', path: '/json' }],
  'db-read': [
    { method: 'GET', path: '/db-read' },
    { method: 'GET', path: '/db-read?type=paginated&page=1&limit=20' },
    { method: 'GET', path: '/db-read?type=join' },
  ],
  'db-write': [
    {
      method: 'POST',
      path: '/db-write',
      body: JSON.stringify({ operation: 'insert', count: 1 }),
    },
    {
      method: 'POST',
      path: '/db-write',
      body: JSON.stringify({ operation: 'update', count: 1 }),
    },
    {
      method: 'POST',
      path: '/db-write',
      body: JSON.stringify({ operation: 'bulk', count: 10 }),
    },
  ],
  cpu: [
    { method: 'GET', path: '/cpu?type=sha256' },
    { method: 'GET', path: '/cpu?type=gzip' },
    { method: 'GET', path: '/cpu?type=math' },
    { method: 'GET', path: '/cpu?type=fibonacci&n=30' },
    { method: 'GET', path: '/cpu?type=image' },
  ],
  io: [
    { method: 'GET', path: '/io?type=redis' },
    { method: 'GET', path: '/io?type=file' },
    { method: 'GET', path: '/io?type=http' },
    { method: 'GET', path: '/io?type=websocket' },
  ],
};

const endpoints = endpointsByScenario[scenario] || endpointsByScenario.plaintext;

export default function () {
  for (const ep of endpoints) {
    group(ep.path, () => {
      const params = { headers: { 'Content-Type': 'application/json' } };
      const res =
        ep.method === 'POST'
          ? http.post(`${baseUrl}${ep.path}`, ep.body, params)
          : http.get(`${baseUrl}${ep.path}`);
      check(res, { 'status 2xx': (r) => r.status >= 200 && r.status < 300 });
    });
    sleep(0.01);
  }
}

export function handleSummary(data) {
  const report = {
    service,
    scenario,
    phase: 'benchmark',
    suite: 'isolated',
    timestamp: new Date().toISOString(),
    metrics: {
      rps: data.metrics.http_reqs?.values?.rate ?? 0,
      avg_latency_ms: data.metrics.http_req_duration?.values?.avg ?? 0,
      p95_ms: data.metrics.http_req_duration?.values['p(95)'] ?? 0,
      p99_ms: data.metrics.http_req_duration?.values['p(99)'] ?? 0,
      error_rate: data.metrics.http_req_failed?.values?.rate ?? 0,
      total_requests: data.metrics.http_reqs?.values?.count ?? 0,
    },
    config: {
      vus,
      duration,
      base_url: baseUrl,
      variants: endpoints.map((e) => e.path),
    },
  };
  return {
    stdout: JSON.stringify(report, null, 2),
    [`/reports/k6-${service}-${scenario}-${Date.now()}.json`]: JSON.stringify(report, null, 2),
  };
}
