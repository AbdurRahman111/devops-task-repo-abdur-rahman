#!/usr/bin/env bash
# Deploy an image on this host; roll back to the previous one if /health fails.
# Usage: deploy.sh <image:tag>
set -euo pipefail

readonly NAME="devops-task"
readonly ENV_FILE="/etc/devops-task.env"
readonly HOST_PORT="${HOST_PORT:-80}"
readonly NEW_IMAGE="${1:?usage: deploy.sh <image:tag>}"

# ENVIRONMENT, AWS_REGION and LOG_GROUP are written here by the bootstrap script.
if [[ -f "$ENV_FILE" ]]; then
  # shellcheck source=/dev/null
  source "$ENV_FILE"
fi

start_container() {
  local image="$1"
  local log_args=()
  if [[ -n "${LOG_GROUP:-}" ]]; then
    log_args=(--log-driver awslogs
      --log-opt "awslogs-region=${AWS_REGION}"
      --log-opt "awslogs-group=${LOG_GROUP}")
  fi
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  docker run -d --name "$NAME" \
    --restart unless-stopped \
    --read-only --cap-drop ALL --security-opt no-new-privileges \
    --memory 128m --cpus 0.5 \
    -p "${HOST_PORT}:8080" \
    -e "ENVIRONMENT=${ENVIRONMENT:-production}" \
    "${log_args[@]}" \
    "$image" >/dev/null
}

smoke_test() {
  local attempt
  for attempt in $(seq 1 15); do
    if curl -fsS --max-time 2 "http://127.0.0.1:${HOST_PORT}/health" >/dev/null; then
      echo "Health check passed (attempt ${attempt})"
      return 0
    fi
    sleep 2
  done
  return 1
}

previous_image="$(docker inspect --format '{{.Config.Image}}' "$NAME" 2>/dev/null || true)"

# Pull before touching the running container, so a bad tag causes no downtime.
docker pull "$NEW_IMAGE"

if start_container "$NEW_IMAGE" && smoke_test; then
  echo "Deployed ${NEW_IMAGE}"
  exit 0
fi

echo "Deploy of ${NEW_IMAGE} failed" >&2
docker logs --tail 50 "$NAME" >&2 || true

if [[ -n "$previous_image" ]]; then
  echo "Rolling back to ${previous_image}" >&2
  if start_container "$previous_image" && smoke_test; then
    echo "Rollback succeeded" >&2
  else
    echo "Rollback failed" >&2
  fi
fi
exit 1
