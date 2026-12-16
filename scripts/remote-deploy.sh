#!/usr/bin/env bash
# remote-deploy.sh - runs ON THE SERVER, not on your computer.
# Usage: bash remote-deploy.sh <tag> [action] [actor]
#   tag    the image version to run, for example a1b2c3d
#   action "deploy" (default) or "rollback"
#   actor  who triggered it (written to the log)
#
# What it does, in order:
#   1. pulls the two images for that tag (nothing running is touched if this fails)
#   2. records the tag in .env so a later manual "docker compose up" uses the same version
#   3. starts the containers
#   4. waits for /api/health to answer (it passes through Nginx, the backend AND the database)
#   5. only if healthy: adds a line to deploy.log
#   6. if NOT healthy: restores the previous good version and exits with an error

set -euo pipefail

TAG="${1:?usage: remote-deploy.sh <tag> [action] [actor]}"
ACTION="${2:-deploy}"
ACTOR="${3:-unknown}"
APP_DIR="${APP_DIR:-/opt/formflow}"
HEALTH_URL="${HEALTH_URL:-http://localhost/api/health}"
HEALTH_TRIES="${HEALTH_TRIES:-30}"
HEALTH_INTERVAL="${HEALTH_INTERVAL:-2}"

# The tag becomes part of a command, so only plain characters are accepted.
if ! [[ "$TAG" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]]; then
  echo "Refusing: the tag contains unexpected characters."
  exit 1
fi
if [ "$TAG" = "latest" ]; then
  echo "Refusing: 'latest' is never deployed. Use a commit tag."
  exit 1
fi

cd "$APP_DIR"
umask 077
touch deploy.log

# Last line of deploy.log = the version that is live now (only healthy versions are ever logged).
PREVIOUS=$(awk 'END { print $2 }' deploy.log)

# A rollback may only go to a version that passed its health check before.
if [ "$ACTION" = "rollback" ]; then
  if ! awk -v t="$TAG" '$2 == t { found = 1 } END { exit !found }' deploy.log; then
    echo "Refusing: $TAG is not in deploy.log, so it was never verified healthy."
    echo "Known good versions:"
    awk '{ print "  " $2 }' deploy.log | sort -u
    exit 1
  fi
fi

set_tag() {
  grep -v '^TAG=' .env > .env.tmp || true
  echo "TAG=$1" >> .env.tmp
  mv .env.tmp .env
  chmod 600 .env
}

wait_healthy() {
  local i
  for i in $(seq 1 "$HEALTH_TRIES"); do
    if curl -fsS "$HEALTH_URL" > /dev/null 2>&1; then
      return 0
    fi
    sleep "$HEALTH_INTERVAL"
  done
  return 1
}

echo "Pulling images for tag $TAG ..."
TAG="$TAG" docker compose pull backend frontend

set_tag "$TAG"
docker compose up -d --no-build --remove-orphans

if wait_healthy; then
  echo "$(date -u +%FT%TZ) $TAG $ACTION $ACTOR" >> deploy.log
  echo "OK: $TAG is live."
  exit 0
fi

echo "FAILED: $TAG did not become healthy."
docker compose logs --tail 40 backend || true

if [ -n "$PREVIOUS" ] && [ "$PREVIOUS" != "$TAG" ]; then
  echo "Restoring the previous good version: $PREVIOUS"
  TAG="$PREVIOUS" docker compose pull backend frontend
  set_tag "$PREVIOUS"
  docker compose up -d --no-build --remove-orphans
  if wait_healthy; then
    echo "$(date -u +%FT%TZ) $PREVIOUS auto-rollback $ACTOR" >> deploy.log
    echo "Previous version $PREVIOUS is live again."
  else
    echo "The previous version is ALSO unhealthy. Manual action is needed."
  fi
else
  echo "There is no previous good version to restore."
fi
exit 1
