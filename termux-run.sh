#!/data/data/com.termux/files/usr/bin/bash
# ARTEX runner for Termux (Android) — no Docker.
#
# Starts the local PostgreSQL cluster provisioned by termux-install.sh
# (when one exists and nothing is listening yet), then runs the artex
# binary under ./start.sh's restart-on-crash supervisor.
#
# Defaults can be overridden by environment or plain artex flags (later
# flags win in Go's flag parsing, so arguments after the defaults here
# override them):
#   ARTEX_TERMUX_ADDR   HTTP listen address (default 127.0.0.1:8787)
#   ARTEX_TERMUX_PROXY  recording proxy address (default 127.0.0.1:8788,
#                       empty disables it)
#   ARTEX_PGDATA        PostgreSQL cluster directory (default ~/artex-pgdata)
#   ARTEX_PG_PORT       PostgreSQL port (default 5432)
#   ARTEX_SANDBOX       sandbox mode (default off; on Termux the binary now
#                       defaults to off by itself — this stays explicit)
# Extra arguments are passed through to the artex binary, e.g.
#   ./termux-run.sh -addr 0.0.0.0:8787
set -euo pipefail
cd "$(cd "$(dirname "$0")" && pwd)"

die() { printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

case "${PREFIX:-}" in
  */com.termux/*) ;;
  *) [ -n "${TERMUX_VERSION:-}" ] || printf '[!] termux-run.sh is meant for Termux; continuing anyway\n' >&2 ;;
esac

PGDATA="${ARTEX_PGDATA:-$HOME/artex-pgdata}"
PGPORT="${ARTEX_PG_PORT:-5432}"

# Start the cluster termux-install.sh created, unless another PostgreSQL
# (external DSN, system service) is already answering on the port.
if [ -f "$PGDATA/PG_VERSION" ] && command -v pg_ctl >/dev/null 2>&1; then
  if ! pg_isready -h 127.0.0.1 -p "$PGPORT" >/dev/null 2>&1; then
    printf '[*] Starting PostgreSQL (%s)\n' "$PGDATA"
    # Same flags as termux-install.sh: loopback TCP + socket in the cluster dir.
    pg_ctl -D "$PGDATA" -l "$PGDATA.log" -w -o "-h 127.0.0.1 -p $PGPORT -k $PGDATA" start \
      || die "PostgreSQL did not start; see: tail -n 50 \"$PGDATA.log\" (or point ARTEX_PG_DSN at another database)"
  fi
fi

# Keep the CPU awake while ARTEX runs (needs the Termux:API app/package;
# harmless when unavailable). Also whitelist Termux in Android battery
# settings, or the system will kill the process when the screen locks.
command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock || true

[ -x ./artex ] || die "./artex binary not found; run ./termux-install.sh first"

# Agent commands run locally on Termux (sandbox=off): include the optional
# toolset directory termux-install.sh populated.
export PATH="$HOME/.local/bin:$PATH"
export ARTEX_SANDBOX="${ARTEX_SANDBOX:-off}"
# The binary also treats Termux as allow-unisolated by construction; the
# explicit env keeps older binaries and the intent obvious in `ps`.
export ARTEX_ALLOW_UNISOLATED="${ARTEX_ALLOW_UNISOLATED:-1}"

# -exec-uid/-exec-gid=-1: no privilege drop exists on Termux (one app UID).
# The binary defaults this itself on Termux now; passing it keeps a rooted
# Termux shell from attempting a drop to a uid Android does not have.
exec ./start.sh \
  -addr "${ARTEX_TERMUX_ADDR:-127.0.0.1:8787}" \
  -proxy "${ARTEX_TERMUX_PROXY:-127.0.0.1:8788}" \
  -exec-uid=-1 -exec-gid=-1 \
  "$@"
