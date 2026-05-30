#!/usr/bin/env bash
# Resolves Docker CLI access (plain docker or sudo docker).
# Override: DOCKER_COMPOSE="sudo docker compose" ./scripts/run-benchmark.sh ...

if [[ -n "${DOCKER_COMPOSE:-}" ]]; then
  DOCKER="${DOCKER:-docker}"
elif docker info >/dev/null 2>&1; then
  DOCKER="docker"
elif sudo docker info >/dev/null 2>&1; then
  DOCKER="sudo docker"
else
  echo "[benchmark] Cannot access Docker. Add your user to the docker group or run with sudo." >&2
  echo "  sudo usermod -aG docker \$USER && newgrp docker" >&2
  exit 1
fi

DOCKER_COMPOSE="${DOCKER_COMPOSE:-$DOCKER compose}"
