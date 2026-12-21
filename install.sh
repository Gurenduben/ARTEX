#!/usr/bin/env bash
# ARTEX install script: native build, no Docker.
#
# This fork deploys on Termux (Android) — see TERMUX.md. On Termux this
# script delegates to termux-install.sh, which provisions PostgreSQL from
# Termux packages. On a workstation it builds the single binary against
# an existing PostgreSQL (ARTEX_PG_DSN or config.json; see
# config.example.json) and leaves database provisioning to you.
set -euo pipefail
cd "$(cd "$(dirname "$0")" && pwd)"

info(){ printf '\033[36m[*]\033[0m %s\n' "$*"; }
ok(){   printf '\033[32m[+]\033[0m %s\n' "$*"; }
warn(){ printf '\033[33m[!]\033[0m %s\n' "$*" >&2; }
die(){  printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

# Termux has no Docker daemon to offer and this fork ships no containers:
# the native Termux installer is the install path there.
if [ -n "${TERMUX_VERSION:-}" ]; then
  exec ./termux-install.sh "$@"
fi
case "${PREFIX:-}" in
  */com.termux/*) exec ./termux-install.sh "$@" ;;
esac

command -v go >/dev/null 2>&1 || die "Go 1.26+ not found (building the binary requires it)"
if [ "${ARTEX_SKIP_FRONTEND:-0}" != "1" ]; then
  command -v node >/dev/null 2>&1 || die "Node.js >= 20.9 not found (required to build the frontend; or set ARTEX_SKIP_FRONTEND=1 to reuse server/webui/dist)"
  command -v npm >/dev/null 2>&1 || die "npm not found (required to build the frontend; or set ARTEX_SKIP_FRONTEND=1 to reuse server/webui/dist)"
  node_major="$(node --version 2>/dev/null | sed 's/^v//' | cut -d. -f1)"
  case "$node_major" in
    ''|*[!0-9]*) die "could not parse node --version" ;;
  esac
  [ "$node_major" -ge 20 ] || die "Node.js >= 20.9 required (found $(node --version))"
else
  [ -d server/webui/dist ] || die "ARTEX_SKIP_FRONTEND=1 but server/webui/dist does not exist"
fi

# The binary needs a PostgreSQL database. Prefer an existing config.json
# or ARTEX_PG_DSN; otherwise write a config.json from ARTEX_PG_* env vars
# (defaults match termux-install.sh: 127.0.0.1:5432, user/db "artex").
if [ -z "${ARTEX_PG_DSN:-}" ] && [ ! -f config.json ]; then
  json_escape(){ printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
  info "Writing config.json from ARTEX_PG_* settings (defaults: 127.0.0.1:5432 artex/artex)"
  {
    printf '{\n  "database": {\n'
    printf '    "host": "%s",\n' "$(json_escape "${ARTEX_PG_HOST:-127.0.0.1}")"
    printf '    "port": %s,\n' "${ARTEX_PG_PORT:-5432}"
    printf '    "user": "%s",\n' "$(json_escape "${ARTEX_PG_USER:-artex}")"
    printf '    "password": "%s",\n' "$(json_escape "${ARTEX_PG_PASSWORD:-}")"
    printf '    "dbname": "%s",\n' "$(json_escape "${ARTEX_PG_DBNAME:-artex}")"
    printf '    "sslmode": "%s"\n' "$(json_escape "${ARTEX_PG_SSLMODE:-disable}")"
    printf '  }\n}\n'
  } > config.json
  chmod 600 config.json
  warn "config.json created — make sure PostgreSQL is running there (createdb artex) or edit the file / set ARTEX_PG_DSN"
else
  ok "Database configuration found (config.json or ARTEX_PG_DSN)"
fi

if [ "${ARTEX_SANDBOX:-}" = "required" ]; then
  warn "ARTEX_SANDBOX=required is set: this deployment ships no agent runner, so tasks will be refused until an external artex-runner answers at ARTEX_RUNNER_URL. Unset it for local execution."
fi

info "Building ARTEX (frontend included unless ARTEX_SKIP_FRONTEND=1)"
ARTEX_OUTPUT="$PWD/artex" ARTEX_COMPRESS=off ./build.sh
[ -x ./artex ] || die "build produced no ./artex binary"
ok "Built ./artex"

cat <<'EOF'

Start ARTEX with:

    ./start.sh

then open http://127.0.0.1:8787 and paste the one-time setup token from
the startup log into /setup. Agent commands run locally in this
deployment (sandbox=off is the default); see TERMUX.md for the
Termux-specific flow and the security trade-off. Backups:
scripts/backup.sh (native pg_dump against ARTEX_PG_DSN / config.json).
EOF
