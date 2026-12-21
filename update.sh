#!/usr/bin/env bash
# ARTEX update script: native build, no Docker.
#
# This fork deploys on Termux (Android) — see TERMUX.md. On Termux this
# script delegates to termux-install.sh (idempotent: keeps config.json,
# data/ and the PostgreSQL cluster, rebuilds the binary). Elsewhere it
# fast-forwards the checkout and rebuilds the binary in place; restart
# the running process afterwards to pick the new build up. No database
# migration step is needed — artex idempotently re-runs schema.sql on
# every start.
set -euo pipefail
cd "$(cd "$(dirname "$0")" && pwd)"

info(){ printf '\033[36m[*]\033[0m %s\n' "$*"; }
ok(){   printf '\033[32m[+]\033[0m %s\n' "$*"; }
warn(){ printf '\033[33m[!]\033[0m %s\n' "$*" >&2; }
die(){  printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

if [ -n "${TERMUX_VERSION:-}" ]; then
  exec ./termux-install.sh "$@"
fi
case "${PREFIX:-}" in
  */com.termux/*) exec ./termux-install.sh "$@" ;;
esac

if command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  info "Updating checkout (git pull --ff-only)"
  git pull --ff-only || warn "git pull failed (dirty tree or diverged history?); rebuilding the current checkout as-is"
else
  warn "not a git working copy: rebuilding the current checkout as-is"
fi

command -v go >/dev/null 2>&1 || die "Go 1.26+ not found (building the binary requires it)"

info "Rebuilding ARTEX (frontend included unless ARTEX_SKIP_FRONTEND=1)"
ARTEX_OUTPUT="$PWD/artex" ARTEX_COMPRESS=off ./build.sh
[ -x ./artex ] || die "build produced no ./artex binary"
ok "Built ./artex (config.json and data/ untouched)"

cat <<'EOF'

Restart ARTEX to run the new build (stop the old ./start.sh / process
first). The database schema migrates itself on startup.
EOF
