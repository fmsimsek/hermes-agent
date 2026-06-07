#!/usr/bin/env bash
set -euo pipefail

HERMES_REPO="${HERMES_REPO:-/opt/quantdata/hermes-agent}"
HERMES_HOME="${HERMES_HOME:-/opt/quantdata/run/quantdata-hermes-home}"
UPSTREAM_REMOTE="${HERMES_UPSTREAM_REMOTE:-upstream}"
UPSTREAM_BRANCH="${HERMES_UPSTREAM_BRANCH:-main}"
WORKTREE_ROOT="${HERMES_UPDATE_WORKTREE_ROOT:-/opt/quantdata/run/hermes-update-worktrees}"
LIVE_BRANCH="${HERMES_LIVE_BRANCH:-quantdata/stable}"
LOCK_FILE="$HERMES_HOME/quantdata-hermes-update.lock"
TIMESTAMP="$(date -u +%Y%m%d-%H%M%S)"
DRY_RUN=0
CHECK_ONLY=0
RESTART_SERVICES=1
KEEP_WORKTREE=0

UV_BIN="${UV_BIN:-/home/ubuntu/.local/bin/uv}"
PYTHON_BIN="${PYTHON_BIN:-$HERMES_REPO/.venv/bin/python}"
UPDATE_EXTRAS=(
  --extra web
  --extra messaging
  --extra cli
  --extra mcp
  --extra acp
  --extra google
  --extra youtube
  --extra homeassistant
  --extra sms
  --extra honcho
)

usage() {
  cat <<'EOF'
QuantData Hermes safe updater

Usage:
  hermes update [--check] [--dry-run] [--no-restart] [--branch BRANCH]

This updater never applies upstream directly to the live Hermes tree.
It fetches upstream, creates a candidate worktree, merges there first,
runs build/syntax verification, then fast-forwards the live QuantData
branch only if the candidate is clean.
EOF
}

log() {
  printf '[quantdata-hermes-update] %s\n' "$*"
}

die() {
  printf '[quantdata-hermes-update] ERROR: %s\n' "$*" >&2
  exit 1
}

run() {
  log "+ $*"
  "$@"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)
      CHECK_ONLY=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --no-restart)
      RESTART_SERVICES=0
      shift
      ;;
    --keep-worktree)
      KEEP_WORKTREE=1
      shift
      ;;
    --branch)
      [[ $# -ge 2 ]] || die "--branch requires a branch name"
      UPSTREAM_BRANCH="$2"
      shift 2
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    --gateway|--backup|--no-backup|--force)
      log "ignoring upstream hermes update flag '$1'; QuantData updater owns safety/backup policy"
      shift
      ;;
    *)
      die "unsupported update argument '$1'. Use --help for supported QuantData updater flags."
      ;;
  esac
done

command -v git >/dev/null || die "git not found"
command -v npm >/dev/null || die "npm not found"
[[ -x "$UV_BIN" ]] || die "uv not found at $UV_BIN"
[[ -x "$PYTHON_BIN" ]] || die "python not found at $PYTHON_BIN"
[[ -d "$HERMES_REPO/.git" ]] || die "Hermes repo not found at $HERMES_REPO"

mkdir -p "$HERMES_HOME" "$WORKTREE_ROOT"
exec 9>"$LOCK_FILE"
flock -n 9 || die "another QuantData Hermes update is already running"

cd "$HERMES_REPO"

if ! git remote get-url "$UPSTREAM_REMOTE" >/dev/null 2>&1; then
  if git remote get-url origin >/dev/null 2>&1; then
    UPSTREAM_REMOTE=origin
  else
    die "no '$UPSTREAM_REMOTE' or 'origin' remote configured"
  fi
fi

START_HEAD="$(git rev-parse HEAD)"
CURRENT_BRANCH="$(git branch --show-current)"
[[ -n "$CURRENT_BRANCH" ]] || die "Hermes repo is in detached HEAD state"

log "repo=$HERMES_REPO"
log "branch=$CURRENT_BRANCH head=$START_HEAD"
log "upstream=$UPSTREAM_REMOTE/$UPSTREAM_BRANCH"

run git fetch --prune "$UPSTREAM_REMOTE" "$UPSTREAM_BRANCH"
UPSTREAM_HEAD="$(git rev-parse FETCH_HEAD)"

if [[ "$CHECK_ONLY" -eq 1 ]]; then
  if git merge-base --is-ancestor "$UPSTREAM_HEAD" "$START_HEAD"; then
    log "no upstream code update required; current branch already contains $UPSTREAM_REMOTE/$UPSTREAM_BRANCH"
  else
    log "upstream update available: $START_HEAD..$UPSTREAM_HEAD"
    git --no-pager log --oneline --decorate --max-count=20 "$START_HEAD..$UPSTREAM_HEAD"
  fi
  exit 0
fi

if [[ "$CURRENT_BRANCH" != "$LIVE_BRANCH" ]]; then
  die "live branch must be '$LIVE_BRANCH' before updating; current branch is '$CURRENT_BRANCH'"
fi

if [[ -n "$(git status --porcelain)" ]]; then
  git status --short >&2
  die "live Hermes tree has uncommitted changes. Commit/stash them before update."
fi

if git merge-base --is-ancestor "$UPSTREAM_HEAD" "$START_HEAD"; then
  log "already up to date; no live changes applied"
  exit 0
fi

BACKUP_BRANCH="backup/quantdata-hermes-$TIMESTAMP"
CANDIDATE_BRANCH="quantdata/update-candidate-$TIMESTAMP"
CANDIDATE_DIR="$WORKTREE_ROOT/$TIMESTAMP"

run git branch "$BACKUP_BRANCH" "$START_HEAD"
run git branch "$CANDIDATE_BRANCH" "$START_HEAD"
run git worktree add "$CANDIDATE_DIR" "$CANDIDATE_BRANCH"

cleanup_candidate() {
  if [[ "$KEEP_WORKTREE" -eq 0 && -e "$CANDIDATE_DIR/.git" ]]; then
    git -C "$HERMES_REPO" worktree remove --force "$CANDIDATE_DIR" >/dev/null 2>&1 || true
  fi
}
trap cleanup_candidate EXIT

log "merging upstream into candidate worktree"
run git -C "$CANDIDATE_DIR" merge --no-edit "$UPSTREAM_HEAD"

log "verifying candidate Python syntax"
run "$PYTHON_BIN" -m compileall -q \
  "$CANDIDATE_DIR/hermes_cli" \
  "$CANDIDATE_DIR/agent" \
  "$CANDIDATE_DIR/gateway" \
  "$CANDIDATE_DIR/tui_gateway"

log "verifying candidate TUI build"
run npm install --prefix "$CANDIDATE_DIR/ui-tui" --package-lock=false --silent --no-fund --no-audit --progress=false
run npm run build --prefix "$CANDIDATE_DIR/ui-tui"

log "verifying candidate dashboard build"
run npm install --prefix "$CANDIDATE_DIR/web" --package-lock=false --silent --no-fund --no-audit --progress=false
run npm run build --prefix "$CANDIDATE_DIR/web"

if [[ "$DRY_RUN" -eq 1 ]]; then
  log "dry run passed; live repo was not changed"
  if [[ "$KEEP_WORKTREE" -eq 1 ]]; then
    log "candidate branch: $CANDIDATE_BRANCH"
    log "backup branch:    $BACKUP_BRANCH"
  else
    cleanup_candidate
    trap - EXIT
    run git branch -D "$CANDIDATE_BRANCH"
    run git branch -D "$BACKUP_BRANCH"
    log "dry run cleanup complete; pass --keep-worktree to retain candidate branches for inspection"
  fi
  exit 0
fi

cd "$HERMES_REPO"
[[ "$(git rev-parse HEAD)" == "$START_HEAD" ]] || die "live HEAD changed during update; aborting"
[[ -z "$(git status --porcelain)" ]] || die "live tree became dirty during update; aborting"

log "fast-forwarding live QuantData branch"
run git merge --ff-only "$CANDIDATE_BRANCH"

log "syncing Python dependencies in live venv"
run "$UV_BIN" sync --locked "${UPDATE_EXTRAS[@]}"

log "building live TUI and dashboard assets"
run npm install --prefix "$HERMES_REPO/ui-tui" --package-lock=false --silent --no-fund --no-audit --progress=false
run npm run build --prefix "$HERMES_REPO/ui-tui"
run npm install --prefix "$HERMES_REPO/web" --package-lock=false --silent --no-fund --no-audit --progress=false
run npm run build --prefix "$HERMES_REPO/web"

if [[ "$RESTART_SERVICES" -eq 1 ]]; then
  log "restarting QuantData Hermes services"
  run sudo systemctl restart quantdata-hermes-gateway.service
  run sudo systemctl restart quantdata-hermes-dashboard.service
  sleep 3
  run curl -fsS http://127.0.0.1:8642/health
  run curl -fsS http://127.0.0.1:9119/ >/dev/null
else
  log "service restart skipped by --no-restart"
fi

cleanup_candidate
trap - EXIT
run git branch -d "$CANDIDATE_BRANCH"
log "update complete"
log "rollback branch, if needed: $BACKUP_BRANCH"
