import Fastify from 'fastify';
import pg from 'pg';
import Redis from 'ioredis';
import { createHash } from 'node:crypto';
import { gzipSync } from 'node:zlib';
import { readFile, writeFile } from 'node:fs/promises';
import client from 'prom-client';

const port = Number(process.env.PORT || 8080);
const databaseUrl = process.env.DATABASE_URL || 'postgres://benchmark:benchmark@localhost:5432/benchmark';
const redisUrl = process.env.REDIS_URL || 'redis://localhost:6379';

const pool = new pg.Pool({ connectionString: databaseUrl, max: 20 });
const redis = new Redis(redisUrl);

const register = new client.Registry();
client.collectDefaultMetrics({ register });
const httpRequests = new client.Counter({
  name: 'benchmark_http_requests_total',
  help: 'Total HTTP requests',
  labelNames: ['endpoint', 'method'],
  registers: [register],
});

const jsonPayload = {
  id: 1,
  name: 'Benchmark',
  active: true,
  roles: ['admin', 'user'],
};

const app = Fastify({ logger: false });

app.addHook('onResponse', async (request) => {
  httpRequests.inc({ endpoint: request.routerPath || request.url, method: request.method });
});

app.get('/health', async () => 'ok');
app.get('/metrics', async (_, reply) => {
  reply.header('Content-Type', register.contentType);
  return register.metrics();
});

app.get('/plaintext', async () => 'Hello World');
app.get('/json', async () => jsonPayload);

app.get('/db-read', async (request) => {
  const type = request.query.type || 'simple';
  if (type === 'paginated') {
    const page = Math.max(Number(request.query.page) || 1, 1);
    const limit = Math.min(Math.max(Number(request.query.limit) || 20, 1), 100);
    const offset = (page - 1) * limit;
    const { rows } = await pool.query(
      'SELECT id, name, active FROM benchmark_users ORDER BY id LIMIT $1 OFFSET $2',
      [limit, offset],
    );
    return rows;
  }
  if (type === 'join') {
    const { rows } = await pool.query(`
      SELECT u.id, u.name, u.active, array_agg(r.role_name) AS roles
      FROM benchmark_users u
      LEFT JOIN benchmark_roles r ON r.user_id = u.id
      GROUP BY u.id, u.name, u.active
      ORDER BY u.id
      LIMIT 50
    `);
    return rows;
  }
  const { rows } = await pool.query('SELECT id, name, active FROM benchmark_users WHERE id = 1');
  return rows[0];
});

app.post('/db-write', async (request) => {
  const body = request.body || {};
  const operation = body.operation || 'insert';
  const count = Math.min(Math.max(Number(body.count) || 1, 1), 1000);
  const ts = Date.now();

  if (operation === 'update') {
    const result = await pool.query('UPDATE benchmark_users SET name = $1 WHERE id = 1', [`Benchmark-${ts}`]);
    return { operation: 'update', rows: result.rowCount };
  }
  if (operation === 'bulk') {
    const client = await pool.connect();
    try {
      await client.query('BEGIN');
      for (let i = 0; i < count; i++) {
        await client.query(
          'INSERT INTO benchmark_items (user_id, title, body) VALUES (1, $1, $2)',
          [`bulk-${i}`, 'bulk insert'],
        );
      }
      await client.query('COMMIT');
    } catch (err) {
      await client.query('ROLLBACK');
      throw err;
    } finally {
      client.release();
    }
    return { operation: 'bulk', inserted: count };
  }
  const result = await pool.query(
    'INSERT INTO benchmark_items (user_id, title, body) VALUES (1, $1, $2) RETURNING id',
    [`item-${ts}`, 'single insert'],
  );
  return { operation: 'insert', id: result.rows[0].id };
});

app.get('/cpu', async (request) => {
  const type = request.query.type || 'sha256';
  if (type === 'gzip') {
    const data = Buffer.alloc(4096 * 7, 'benchmark');
    const compressed = gzipSync(data);
    return { compressed_bytes: compressed.length };
  }
  if (type === 'math') {
    let sum = 0;
    for (let i = 1; i <= 100000; i++) {
      sum += Math.sqrt(i) * Math.sin(i);
    }
    return { result: sum };
  }
  if (type === 'fibonacci') {
    const n = Math.min(Number(request.query.n) || 35, 45);
    return { fibonacci: fib(n) };
  }
  if (type === 'image') {
    const buffer = Buffer.alloc(128 * 128 * 4);
    for (let y = 0; y < 128; y++) {
      for (let x = 0; x < 128; x++) {
        const idx = (128 * y + x) * 4;
        buffer[idx] = x * 2;
        buffer[idx + 1] = y * 2;
        buffer[idx + 2] = 128;
        buffer[idx + 3] = 255;
      }
    }
    return { png_bytes: buffer.length };
  }
  const hash = createHash('sha256').update('benchmark-payload'.repeat(256)).digest('hex');
  return { sha256: hash };
});

app.get('/io', async (request) => {
  const type = request.query.type || 'redis';
  if (type === 'file') {
    const path = '/tmp/benchmark-io.txt';
    let content;
    try {
      content = await readFile(path);
    } catch {
      content = Buffer.from('benchmark-file-content');
      await writeFile(path, content);
    }
    return { bytes: content.length };
  }
  if (type === 'http') {
    const response = await fetch(`http://127.0.0.1:${port}/health`);
    return { status: response.status };
  }
  if (type === 'websocket') {
    return { websocket: 'supported via upgrade' };
  }
  const key = `benchmark:${Date.now()}`;
  await redis.set(key, 'value', 'EX', 30);
  const value = await redis.get(key);
  return { redis_key: key, value };
});

function fib(n) {
  if (n <= 1) return n;
  return fib(n - 1) + fib(n - 2);
}

app.listen({ port, host: '0.0.0.0' }, (err) => {
  if (err) {
    console.error(err);
    process.exit(1);
  }
  console.log(`node-fastify listening on :${port}`);
});
