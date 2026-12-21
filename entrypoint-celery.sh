#!/bin/bash

# Source common functions
source /app/bublik/entrypoint-common.sh

# Set umask
setup_umask

# Create required directories
echo "Setting up required directories..."
ensure_directory "${BUBLIK_LOGDIR}"
ensure_directory "${BUBLIK_DOCKER_DATA_DIR}/django-logs"
ensure_directory "${TMPDIR}"

# Set proper permissions for all directories
setup_permissions "${BUBLIK_LOGDIR}" "${BUBLIK_DOCKER_DATA_DIR}/django-logs" "${TMPDIR}"

# The live logs spool, where it is mounted (mcp, celery): a bind
# mount arrives root-owned, and these read and write it as django's user, so a
# worker that starts before django does not find it locked.
LIVE_LOGS_DIR="${LIVE_LOGS_DIR:-/app/bublik/live-logs}"
if [ -d "${LIVE_LOGS_DIR}" ]; then
  setup_private_directory "${LIVE_LOGS_DIR}"
fi

# Execute command as the specified user
exec_as_user "$@" 