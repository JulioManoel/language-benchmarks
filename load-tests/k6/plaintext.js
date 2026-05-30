import http from 'k6/http';
import { check, sleep } from 'k6';
import { Trend, Rate, Counter } from 'k6/metrics';

const targetRps = __ENV.TARGET_RPS || '10000';
const duration = __ENV.DURATION || '2m';
const service = __ENV.SERVICE || 'go';
const baseUrl = __ENV.BASE_URL || `http://nginx:8080/${service}`;

export const options = {
  scenarios: {
    benchmark: {
      executor: 'constant-arrival-rate',
      rate: parseInt(targetRps, 10),
      timeUnit: '1s',
      duration,
      preAllocatedVUs: 500,
      maxVUs: 5000,
    },
  },
  thresholds: {
    http_req_failed: ['rate<0.01'],
    http_req_duration: ['p(95)<500', 'p(99)<1000'],
  },
};

const latencyTrend = new Trend('custom_latency', true);
const errorRate = new Rate('custom_errors');
const requestCounter = new Counter('custom_requests');

export default function () {
  const res = http.get(`${baseUrl}/plaintext`);
  latencyTrend.add(res.timings.duration);
  requestCounter.add(1);
  const ok = check(res, {
    'status is 200': (r) => r.status === 200,
    'body is Hello World': (r) => r.body === 'Hello World',
  });
  errorRate.add(!ok);
  sleep(0.001);
}

export function handleSummary(data) {
  const report = {
    service,
    endpoint: '/plaintext',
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
      target_rps: targetRps,
      duration,
      base_url: baseUrl,
    },
  };
  return {
    stdout: JSON.stringify(report, null, 2),
    [`/reports/k6-${service}-plaintext-${Date.now()}.json`]: JSON.stringify(report, null, 2),
  };
}
