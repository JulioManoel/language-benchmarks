#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPORTS_DIR="$ROOT_DIR/reports"
OUTPUT="$REPORTS_DIR/consolidated-$(date +%Y%m%d-%H%M%S).json"

mkdir -p "$REPORTS_DIR"

python3 - <<'PY' "$REPORTS_DIR" "$OUTPUT"
import json
import sys
from datetime import datetime, timezone
from pathlib import Path

reports_dir = Path(sys.argv[1])
output = Path(sys.argv[2])

entries = []
for path in sorted(reports_dir.glob("k6-*.json")):
    try:
        data = json.loads(path.read_text())
        if data.get("phase") == "warmup":
            continue
        scenario = data.get("scenario") or data.get("endpoint") or data.get("suite", "unknown")
        entries.append({
            "source": path.name,
            "service": data.get("service"),
            "scenario": scenario,
            "phase": data.get("phase", "benchmark"),
            "metrics": data.get("metrics", {}),
            "config": data.get("config", {}),
            "timestamp": data.get("timestamp"),
        })
    except (json.JSONDecodeError, OSError):
        continue

report = {
    "generated_at": datetime.now(timezone.utc).isoformat(),
    "total_runs": len(entries),
    "runs": entries,
    "summary_by_service": {},
    "summary_by_service_scenario": {},
}

by_service = {}
by_service_scenario = {}
for entry in entries:
    svc = entry.get("service") or "unknown"
    scenario = entry.get("scenario") or "unknown"
    metrics = entry.get("metrics", {})
    by_service.setdefault(svc, []).append(metrics)
    by_service_scenario.setdefault(f"{svc}:{scenario}", []).append(metrics)

for svc, metrics_list in by_service.items():
    rps_values = [m.get("rps", 0) for m in metrics_list if m]
    p95_values = [m.get("p95_ms", 0) for m in metrics_list if m]
    report["summary_by_service"][svc] = {
        "runs": len(metrics_list),
        "avg_rps": sum(rps_values) / len(rps_values) if rps_values else 0,
        "avg_p95_ms": sum(p95_values) / len(p95_values) if p95_values else 0,
    }

for key, metrics_list in by_service_scenario.items():
    rps_values = [m.get("rps", 0) for m in metrics_list if m]
    p95_values = [m.get("p95_ms", 0) for m in metrics_list if m]
    report["summary_by_service_scenario"][key] = {
        "runs": len(metrics_list),
        "avg_rps": sum(rps_values) / len(rps_values) if rps_values else 0,
        "avg_p95_ms": sum(p95_values) / len(p95_values) if p95_values else 0,
    }

output.write_text(json.dumps(report, indent=2))
print(f"Consolidated report: {output}")
PY
