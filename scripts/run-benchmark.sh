#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# shellcheck source=docker-env.sh
source "$ROOT_DIR/scripts/docker-env.sh"

SERVICE="${1:-go}"
SCENARIO="${2:-plaintext}"

DURATION="${DURATION:-2m}"
WARMUP="${WARMUP:-2m}"
CONNECTIONS="${CONNECTIONS:-200}"
THREADS="${THREADS:-8}"
MODE="${MODE:-single}"

# plaintext → TARGET_RPS (constant-arrival-rate). full-suite / isolated → VUS.
if [[ "$SCENARIO" == "plaintext" ]]; then
  TARGET_RPS="${TARGET_RPS:-${VUS:-10000}}"
  WARMUP_RPS="${WARMUP_RPS:-1000}"
else
  VUS="${VUS:-50}"
  TARGET_RPS="${TARGET_RPS:-10000}"
fi

if [[ "$SERVICE" == "all" ]]; then
  MODE="parallel"
  SERVICE="go"
fi

SERVICES=(go rust java node)
REPORTS_DIR="$ROOT_DIR/reports"
mkdir -p "$REPORTS_DIR"
# k6 runs as non-root; ensure the mounted reports volume is writable
chmod a+rwx "$REPORTS_DIR" 2>/dev/null || true
K6_USER="${K6_USER:-$(id -u):$(id -g)}"

log() {
  echo "[benchmark] $*"
}

compose_network() {
  $DOCKER compose ps -q nginx 2>/dev/null | head -1 | xargs -r "$DOCKER" inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{end}}' 2>/dev/null || true
}

wait_healthy() {
  local url="$1"
  for _ in $(seq 1 60); do
    if curl -sf "$url/health" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  echo "Service not healthy: $url" >&2
  return 1
}

run_k6() {
  local svc="$1"
  local script="$2"

  if [[ "$SCENARIO" == "plaintext" ]]; then
    log "k6 warmup ($WARMUP @ ${WARMUP_RPS} req/s) on $svc"
    $DOCKER_COMPOSE --profile load-test run --rm --user "$K6_USER" \
      -e SERVICE="$svc" \
      -e BASE_URL="http://nginx:8080/${svc}" \
      -e DURATION="$WARMUP" \
      -e TARGET_RPS="$WARMUP_RPS" \
      k6 run "/scripts/${script}"

    log "k6 benchmark ($DURATION @ ${TARGET_RPS} req/s) on $svc"
    $DOCKER_COMPOSE --profile load-test run --rm --user "$K6_USER" \
      -e SERVICE="$svc" \
      -e BASE_URL="http://nginx:8080/${svc}" \
      -e DURATION="$DURATION" \
      -e TARGET_RPS="$TARGET_RPS" \
      k6 run "/scripts/${script}"
  else
    log "k6 warmup ($WARMUP, ${VUS} VUs) on $svc"
    $DOCKER_COMPOSE --profile load-test run --rm --user "$K6_USER" \
      -e SERVICE="$svc" \
      -e BASE_URL="http://nginx:8080/${svc}" \
      -e DURATION="$WARMUP" \
      -e VUS="${VUS}" \
      k6 run "/scripts/${script}"

    log "k6 benchmark ($DURATION, ${VUS} VUs) on $svc"
    $DOCKER_COMPOSE --profile load-test run --rm --user "$K6_USER" \
      -e SERVICE="$svc" \
      -e BASE_URL="http://nginx:8080/${svc}" \
      -e DURATION="$DURATION" \
      -e VUS="${VUS}" \
      k6 run "/scripts/${script}"
  fi
}

run_wrk() {
  local svc="$1"
  # wrk runs inside Docker — use service hostname, not localhost
  local url="http://nginx:8080/${svc}"
  local network
  network=$(compose_network)
  if [[ -z "$network" ]]; then
    network="benchmark-platform_benchmark-net"
  fi
  log "wrk on $svc ($CONNECTIONS connections, $THREADS threads, network=$network)"
  log "wrk target: ${url}/plaintext"
  $DOCKER run --rm --network "$network" \
    -v "$ROOT_DIR/load-tests/wrk:/scripts:ro" \
    williamyeh/wrk \
    -t"$THREADS" -c"$CONNECTIONS" -d"${DURATION%s}" \
    -s /scripts/plaintext.lua \
    "${url}/plaintext" | tee "$REPORTS_DIR/wrk-${svc}-$(date +%s).txt"
}

run_services() {
  if [[ "$MODE" == "parallel" ]]; then
    log "Parallel mode: testing ${SERVICES[*]} (1st argument ignored)"
    for svc in "${SERVICES[@]}"; do
      run_k6 "$svc" "${SCENARIO}.js" &
    done
    wait
  else
    run_k6 "$SERVICE" "${SCENARIO}.js"
  fi
}

main() {
  log "Using: $DOCKER_COMPOSE"
  log "Starting infrastructure..."
  $DOCKER_COMPOSE up -d postgres redis go-service rust-service java-service node-service nginx prometheus grafana loki

  for svc in "${SERVICES[@]}"; do
    wait_healthy "http://localhost:8080/${svc}" || true
  done

  case "$SCENARIO" in
    plaintext|full-suite|json|db-read|db-write|cpu|io)
      if [[ "$SCENARIO" != "plaintext" && "$SCENARIO" != "full-suite" ]]; then
        SCENARIO_JS="isolated.js"
        export SCENARIO_K6="$SCENARIO"
        run_k6_once() {
          local svc="$1"
          log "k6 ($SCENARIO_K6) VUS=${VUS} DURATION=${DURATION} on $svc"
          $DOCKER_COMPOSE --profile load-test run --rm --user "$K6_USER" \
            -e SERVICE="$svc" \
            -e SCENARIO="$SCENARIO_K6" \
            -e BASE_URL="http://nginx:8080/${svc}" \
            -e DURATION="$DURATION" \
            -e VUS="${VUS}" \
            k6 run /scripts/isolated.js
        }
        if [[ "$MODE" == "parallel" ]]; then
          for svc in "${SERVICES[@]}"; do run_k6_once "$svc" & done
          wait
        else
          run_k6_once "$SERVICE"
        fi
      else
        run_services
      fi
      ;;
    wrk)
      run_wrk "$SERVICE"
      ;;
    *)
      echo "Unknown scenario: $SCENARIO (plaintext|full-suite|wrk)" >&2
      exit 1
      ;;
  esac

  log "Generating consolidated report..."
  "$ROOT_DIR/scripts/generate-report.sh"
  log "Done. Reports in $REPORTS_DIR"
}

main "$@"
