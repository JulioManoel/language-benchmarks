# Benchmark Platform — Go vs Rust vs Java vs Node.js

Plataforma padronizada de benchmark conforme o SDD, comparando desempenho entre stacks com os mesmos endpoints, payload e infraestrutura Docker.

## Stack

| Linguagem | Framework |
|-----------|-----------|
| Go | Fiber |
| Rust | Axum |
| Java | Spring Boot WebFlux |
| Node.js | Fastify |

## Endpoints padrão

| Método | Path | Descrição |
|--------|------|-----------|
| GET | `/plaintext` | Hello World |
| GET | `/json` | JSON fixo padronizado |
| GET | `/db-read?type=simple\|paginated\|join` | Leitura PostgreSQL |
| POST | `/db-write` | `{ "operation": "insert\|update\|bulk", "count": N }` |
| GET | `/cpu?type=sha256\|gzip\|math\|fibonacci\|image` | CPU-bound |
| GET | `/io?type=redis\|file\|http\|websocket` | I/O-bound |

## Estrutura

```
benchmark-platform/
├── services/          # go, rust, java, node
├── load-tests/        # k6, wrk, autocannon
├── monitoring/        # Prometheus, Grafana, Loki
├── scripts/           # Orquestração e relatórios
├── reports/           # Resultados JSON exportados
└── docker-compose.yml
```

## Início rápido

```bash
cd benchmark-platform
docker compose up -d --build
# Se aparecer "permission denied" no Docker socket, use sudo ou adicione seu usuário ao grupo docker:
# sudo usermod -aG docker $USER && newgrp docker
```

Os scripts em `scripts/` detectam automaticamente se precisam de `sudo docker`.

Serviços via reverse proxy (nginx):

- Go: http://localhost:8080/go/
- Rust: http://localhost:8080/rust/
- Java: http://localhost:8080/java/
- Node: http://localhost:8080/node/

Observabilidade:

- Grafana: http://localhost:3000 (admin / admin)
- Prometheus: http://localhost:9090

## Matriz completa (todas linguagens + cenários isolados + full-suite)

Com Docker já rodando:

```bash
chmod +x scripts/run-language-matrix.sh
./scripts/run-language-matrix.sh
```

Padrão: `VUS=1000`, `DURATION=2m`, warmup único por linguagem (`WARMUP=2m`, `WARMUP_VUS=50`).

Por linguagem (go → rust → java → node): warmup → plaintext → json → db-read → db-write → cpu → io → full-suite.

```bash
VUS=200 DURATION=1m ./scripts/run-language-matrix.sh
```

## TARGET_RPS vs VUS

| Modo | Onde | O que você controla | O que o relatório mostra |
|------|------|---------------------|---------------------------|
| **TARGET_RPS** | `plaintext.js` (k6 `constant-arrival-rate`) | Meta de req/s | k6 tenta atingir essa taxa |
| **VUS** | `isolated.js`, `full-suite.js`, matriz | Usuários virtuais em paralelo | RPS **medido** (resultado) |

Na matriz (`run-language-matrix.sh`) só entram **VUS** e **DURATION** — o RPS do JSON é o throughput real alcançado.

## Executar benchmark

Benchmark individual (Go, plaintext):

```bash
./scripts/run-benchmark.sh go plaintext
```

Benchmark simultâneo (Go, Rust, Java e Node ao mesmo tempo):

```bash
MODE=parallel ./scripts/run-benchmark.sh all plaintext
# ou: ./scripts/run-benchmark.sh all plaintext   (all já ativa MODE=parallel)
```

O 1º argumento (`go`, `rust`, etc.) é **ignorado** em modo paralelo — só existe por compatibilidade com o modo single. Use `all` para deixar explícito.

Suite completa de endpoints:

```bash
./scripts/run-benchmark.sh rust full-suite
```

Configurar carga:

```bash
TARGET_RPS=50000 DURATION=5m CONNECTIONS=500 ./scripts/run-benchmark.sh go plaintext
```

wrk (usa `CONNECTIONS` e `THREADS`, não `TARGET_RPS`):

```bash
DURATION=30s CONNECTIONS=200 ./scripts/run-benchmark.sh go wrk
```

autocannon (host com Node):

```bash
cd load-tests/autocannon
SERVICE=node BASE_URL=http://localhost:8080/node ./run.sh
```

## Relatórios (RF-04, RF-05)

Após cada execução k6, JSON é gravado em `reports/`. Consolidação:

```bash
./scripts/generate-report.sh
```

## Métricas coletadas

- RPS, latência média, P95, P99
- Taxa de erro
- CPU e memória (Prometheus / Grafana)
- Export JSON para histórico em `reports/`

## Requisitos

- Docker Engine 24+
- Docker Compose v2
- ~4 GB RAM livres para subir todos os serviços

## Fases de carga (SDD §13)

Configuração em `scripts/benchmark-config.json`:

1. Warmup — 2 min
2. Moderada — 10k req/s
3. Alta — 100k req/s
4. Extrema — 500k req/s

Ajuste `TARGET_RPS` e `DURATION` conforme o hardware disponível.
