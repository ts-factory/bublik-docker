#!/bin/bash

source /app/bublik/entrypoint-common.sh

setup_umask

echo "Setting up required directories..."
ANALYTICS_DB_DIR="$(dirname "${ANALYTICS_DB_PATH:-/app/bublik/analytics/analytics.sqlite3}")"
AI_CHAT_FILES_DIR="${AI_CHAT_FILE_STORAGE_DIR:-/app/bublik/ai-chat-files}"
LIVE_LOGS_DIR="${LIVE_LOGS_DIR:-/app/bublik/live-logs}"
ensure_directory "${BUBLIK_LOGDIR}"
ensure_directory "/app/bublik/logs"
ensure_directory "${ANALYTICS_DB_DIR}"
ensure_directory "${AI_CHAT_FILES_DIR}"
ensure_directory "${LIVE_LOGS_DIR}"
ensure_directory "${BUBLIK_DOCKER_DATA_DIR}/django-logs"
ensure_directory "${BUBLIK_DOCKER_DATA_DIR}/te-logs/logs"
ensure_directory "${BUBLIK_DOCKER_DATA_DIR}/te-logs/incoming"
ensure_directory "${BUBLIK_DOCKER_DATA_DIR}/te-logs/bad"

setup_permissions "${BUBLIK_LOGDIR}" "${BUBLIK_DOCKER_DATA_DIR}/django-logs" "/app/bublik/logs"

echo "Collect Static Files"
python manage.py collectstatic --noinput

echo "Apply Database Migrations"
python manage.py migrate

ANALYTICS_ENABLED_NORMALIZED=$(echo "${ANALYTICS_ENABLED:-0}" | tr '[:upper:]' '[:lower:]')
if [ "$ANALYTICS_ENABLED_NORMALIZED" = "1" ] || [ "$ANALYTICS_ENABLED_NORMALIZED" = "true" ] || [ "$ANALYTICS_ENABLED_NORMALIZED" = "yes" ]; then
  echo "Apply Analytics Database Migrations"
  python manage.py migrate --database=analytics
fi

echo "Initialize configs"
python manage.py initialize_configs

echo "Creating Superuser"
python manage.py shell << EOF
from django.contrib.auth import get_user_model
User = get_user_model()
SUPERUSER_EMAIL = '${DJANGO_SUPERUSER_EMAIL:-admin@bublik.com}'
SUPERUSER_PASSWORD = '${DJANGO_SUPERUSER_PASSWORD:-admin}'
if not User.objects.filter(email=SUPERUSER_EMAIL).exists():
    User.objects.create_superuser(
        email=SUPERUSER_EMAIL,
        password=SUPERUSER_PASSWORD,
    )
    print(f'Superuser created with email: {SUPERUSER_EMAIL}')
else:
    print(f'Superuser with email {SUPERUSER_EMAIL} already exists.')
EOF

setup_runtime_permissions "${ANALYTICS_DB_DIR}"
setup_private_directory "${AI_CHAT_FILES_DIR}"
# The live logs spool is a bind mount too, so it arrives root-owned; django
# (and mcp, as the same user) writes to it.
setup_private_directory "${LIVE_LOGS_DIR}"

# Live requests sweep the spool at most every few minutes, so a quiet server
# would neither mark a dead TE host's run interrupted (LIVE_LOGS_STALE_AFTER)
# nor delete the spools of runs a final import in Celery took over. Sweep it
# every LIVE_LOGS_SWEEP_INTERVAL seconds as well, as the user django runs as,
# for as long as django runs; 0 leaves it to requests (or your own cron).
start_live_logs_sweep() {
  local every="${LIVE_LOGS_SWEEP_INTERVAL:-600}"
  local as_user=()
  if [ "${every}" -le 0 ] 2>/dev/null; then
    return
  fi
  if [ "$(id -u)" -eq 0 ]; then
    as_user=(gosu "${HOST_UID:-1000}:${HOST_GID:-1000}")
  fi
  echo "Sweeping the live logs spool every ${every}s"
  (
    while sleep "${every}"; do
      "${as_user[@]}" python manage.py prune_live_logs || echo "Live logs sweep failed" >&2
    done
  ) &
}

LIVE_LOGS_ENABLED_NORMALIZED=$(echo "${LIVE_LOGS_ENABLED:-0}" | tr '[:upper:]' '[:lower:]')
if [ "$LIVE_LOGS_ENABLED_NORMALIZED" = "1" ] || [ "$LIVE_LOGS_ENABLED_NORMALIZED" = "true" ] || [ "$LIVE_LOGS_ENABLED_NORMALIZED" = "yes" ]; then
  start_live_logs_sweep
fi

exec_as_user "$@" 
