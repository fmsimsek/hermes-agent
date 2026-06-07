#!/usr/bin/env bash
set -euo pipefail

unset PYTHONPATH
unset PYTHONHOME

HERMES_REPO="${HERMES_REPO:-/opt/quantdata/hermes-agent}"

export HERMES_HOME="${HERMES_HOME:-/opt/quantdata/run/quantdata-hermes-home}"
export CODEX_HOME="${CODEX_HOME:-/home/ubuntu/.codex}"

case "${1:-}" in
  update|upgrade|self-update)
    shift || true
    exec "$HERMES_REPO/scripts/quantdata-hermes-safe-update.sh" "$@"
    ;;
esac

cd "$HERMES_REPO"
exec "$HERMES_REPO/.venv/bin/hermes" "$@"
