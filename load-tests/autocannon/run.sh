#!/usr/bin/env bash
set -euo pipefail

SERVICE="${SERVICE:-go}"
BASE_URL="${BASE_URL:-http://localhost:8080/${SERVICE}}"
CONNECTIONS="${CONNECTIONS:-100}"
DURATION="${DURATION:-30}"
OUTPUT_DIR="${OUTPUT_DIR:-../../reports}"

mkdir -p "$OUTPUT_DIR"
TIMESTAMP=$(date +%s)
OUTPUT_FILE="${OUTPUT_DIR}/autocannon-${SERVICE}-plaintext-${TIMESTAMP}.json"

npx --yes autocannon \
  -c "$CONNECTIONS" \
  -d "$DURATION" \
  --json \
  "${BASE_URL}/plaintext" > "$OUTPUT_FILE"

echo "Report saved to $OUTPUT_FILE"
