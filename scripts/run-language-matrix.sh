#!/usr/bin/env bash
# Runs each language sequentially: isolated scenarios (all variants) + full-suite.
# Assumes docker compose stack is already up.
#
# Defaults: VUS=1000, DURATION=2m, one warmup per language (WARMUP=2m, WARMUP_VUS=50)
#
# Usage:
#   ./scripts/run-language-matrix.sh
#   VUS=200 DURATION=1m ./scripts/run-language-matrix.sh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# shellcheck source=docker-env.sh
source "$ROOT_DIR/scripts/docker-env.sh"

VUS="${VUS:-1000}"
DURATION="${DURATION:-2m}"
WARMUP="${WARMUP:-2m}"
WARMUP_VUS="${WARMUP_VUS:-50}"

SERVICES=(go rust java node)
ISOLATED_SCENARIOS=(plaintext json db-read db-write cpu io)
REPORTS_DIR="$ROOT_DIR/reports"

mkdir -p "$REPORTS_DIR"
chmod a+rwx "$REPORTS_DIR" 2>/dev/null || true
K6_USER="${K6_USER:-$(id -u):$(id -g)}"

log() {
  echo "[matrix] $*"
}

wait_healthy() {
  local url="$1"
  for _ in $(seq 1 30); do
    if curl -sf "$url/health" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  log "WARN: health check failed for $url (continuing)"
  return 1
}

run_k6_script() {
  local svc="$1"
  local script="$2"
  shift 2
  $DOCKER_COMPOSE --profile load-test run --rm --user "$K6_USER" \
    -e SERVICE="$svc" \
    -e BASE_URL="http://nginx:8080/${svc}" \
    -e DURATION="$DURATION" \
    -e VUS="$VUS" \
    "$@" \
    k6 run "/scripts/${script}"
}

run_warmup() {
  local svc="$1"
  log "Warmup for ${svc} (${WARMUP}, ${WARMUP_VUS} VUs) — not saved to reports/"
  $DOCKER_COMPOSE --profile load-test run --rm --user "$K6_USER" \
    -e SERVICE="$svc" \
    -e BASE_URL="http://nginx:8080/${svc}" \
    -e DURATION="$WARMUP" \
    -e VUS="$WARMUP_VUS" \
    k6 run /scripts/warmup.js
}

run_isolated() {
  local svc="$1"
  local scenario="$2"
  log "Benchmark ${svc} / ${scenario} (VUS=${VUS}, DURATION=${DURATION})"
  $DOCKER_COMPOSE --profile load-test run --rm --user "$K6_USER" \
    -e SERVICE="$svc" \
    -e SCENARIO="$scenario" \
    -e BASE_URL="http://nginx:8080/${svc}" \
    -e DURATION="$DURATION" \
    -e VUS="$VUS" \
    k6 run /scripts/isolated.js
}

run_full_suite() {
  local svc="$1"
  log "Benchmark ${svc} / full-suite (VUS=${VUS}, DURATION=${DURATION})"
  run_k6_script "$svc" "full-suite.js"
}

main() {
  log "Using: $DOCKER_COMPOSE"
  log "Config: VUS=${VUS} DURATION=${DURATION} WARMUP=${WARMUP} (warmup VUs=${WARMUP_VUS})"
  log "Assuming infrastructure is already running (no docker compose up)"

  for svc in "${SERVICES[@]}"; do
    log "======== Language: ${svc} ========"
    wait_healthy "http://localhost:8080/${svc}" || true

    run_warmup "$svc"

    for scenario in "${ISOLATED_SCENARIOS[@]}"; do
      run_isolated "$svc" "$scenario"
    done

    run_full_suite "$svc"
  done

  log "Generating consolidated report..."
  "$ROOT_DIR/scripts/generate-report.sh"
  log "Done. Reports in ${REPORTS_DIR}"
}

main "$@"
