import http from 'k6/http';
import { check } from 'k6';

const service = __ENV.SERVICE || 'go';
const baseUrl = __ENV.BASE_URL || `http://nginx:8080/${service}`;
const duration = __ENV.DURATION || '2m';
const vus = parseInt(__ENV.VUS || '50', 10);

export const options = {
  vus,
  duration,
};

export default function () {
  const res = http.get(`${baseUrl}/plaintext`);
  check(res, { 'status is 200': (r) => r.status === 200 });
}
