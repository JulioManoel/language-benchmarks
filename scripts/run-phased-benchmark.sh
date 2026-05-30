#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SERVICE="${1:-go}"
SCENARIO="${2:-plaintext}"

export WARMUP="${WARMUP:-2m}"

phases=(
  "moderate:10000:5m"
  "high:100000:5m"
  "extreme:500000:5m"
)

echo "[phased] Warmup phase (${WARMUP})"
WARMUP="$WARMUP" TARGET_RPS=1000 DURATION="$WARMUP" \
  "$ROOT_DIR/scripts/run-benchmark.sh" "$SERVICE" "$SCENARIO"

for phase in "${phases[@]}"; do
  IFS=':' read -r name rps duration <<< "$phase"
  echo "[phased] Phase ${name}: ${rps} req/s for ${duration}"
  TARGET_RPS="$rps" DURATION="$duration" \
    "$ROOT_DIR/scripts/run-benchmark.sh" "$SERVICE" "$SCENARIO"
done

echo "[phased] All phases completed for ${SERVICE}"
