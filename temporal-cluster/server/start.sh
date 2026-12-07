#!/bin/sh
# Entrypoint for all four Temporal services. Translates the env vars set in render.yaml into the ones
# the server reads since 1.30, runs the frontend's schema setup if this image has it, then starts the server.
set -eu

# The server now takes its service list from TEMPORAL_SERVICES. Left unset, it starts all four services in every container.
if [ -z "${TEMPORAL_SERVICES:-}" ] && [ -n "${SERVICES:-}" ]; then
    TEMPORAL_SERVICES=$(printf '%s' "$SERVICES" | tr ':' ',')
    export TEMPORAL_SERVICES
fi

# history, matching and worker reach the frontend through its Render hostname; the frontend falls back to its own address.
if [ -z "${PUBLIC_FRONTEND_ADDRESS:-}" ] && [ -n "${TEMPORAL_FRONTEND_HOST:-}" ]; then
    export PUBLIC_FRONTEND_ADDRESS="${TEMPORAL_FRONTEND_HOST}:${FRONTEND_GRPC_PORT:-7233}"
fi

# Only the frontend image (auto-setup/Dockerfile) ships this script.
if [ -f /etc/temporal/auto-setup.sh ]; then
    sh /etc/temporal/auto-setup.sh
fi

exec /etc/temporal/entrypoint.sh
