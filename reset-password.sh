#!/usr/bin/env bash
# =============================================================================
# ARTEX admin password reset script
#
# The login username is fixed as ARTEX; the password is stored as a bcrypt hash on
# the ARTEX row of the users table (in the auth.password_hash setting on a database
# from before that table, which the server moves at its next start). The same
# transaction increments auth.password_version and revokes the account's sessions.
# This script uses pgcrypto to generate the bcrypt hash
# in-database, compatible with the backend (x/crypto/bcrypt). The running process
# reads that version only at startup, so ARTEX must be restarted after a reset.
#
# One deployment (this fork is Termux/native-only; there is no Docker mode):
#   local — the host connects to the database directly with psql. Connection
#           info priority: args > --dsn/$ARTEX_PG_DSN > config.json database.*
#           (on Termux, `pkg install postgresql` provides psql and the cluster
#           termux-install.sh created listens on 127.0.0.1:5432).
#
# Usage examples:
#   ./reset-password.sh                          # local, auto-reads config.json/env, prompts for the new password
#   ./reset-password.sh -p 'New-Passphrase!'     # local, new password given directly (at least 12 characters)
#   ./reset-password.sh --dsn postgres://u:p@h:5432/artex
#   ./reset-password.sh -H 127.0.0.1 -P 5433 -U autopentest -W pass -d artex
#
# Security: new password via env var + psql \getenv (never in argv), auto-escaped
# with :'var' (anti-SQL-injection); DB password via PGPASSWORD, also not in argv.
# =============================================================================
set -euo pipefail

PASS_KEY="auth.password_hash"
VERSION_KEY="auth.password_version"
BCRYPT_COST=10

DSN=""
HOST="" PORT="" USER="" DBPASS="" DBNAME="" SSLMODE=""
CONFIG=""
NEWPASS=""
ASSUME_YES=0

die() { echo "error: $*" >&2; exit 1; }
info() { echo "· $*" >&2; }

usage() { sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

# ---- Argument parsing -------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dsn)            DSN="${2:-}"; shift 2 ;;
    -H|--host)        HOST="${2:-}"; shift 2 ;;
    -P|--port)        PORT="${2:-}"; shift 2 ;;
    -U|--user)        USER="${2:-}"; shift 2 ;;
    -W|--db-password) DBPASS="${2:-}"; shift 2 ;;
    -d|--dbname)      DBNAME="${2:-}"; shift 2 ;;
    --sslmode)        SSLMODE="${2:-}"; shift 2 ;;
    --config)         CONFIG="${2:-}"; shift 2 ;;
    -p|--new-password) NEWPASS="${2:-}"; shift 2 ;;
    -y|--yes)         ASSUME_YES=1; shift ;;
    -h|--help)        usage ;;
    *) die "unknown argument: $1 (see -h for usage)" ;;
  esac
done

# ---- Read database.* from config.json (local mode only, and only when no explicit connection is given) -----
# Prefer python3 for parsing (robust); fall back to grep when python3 is missing (config.json is a flat per-key file).
read_config_json() {
  local path="$1"
  [[ -f "$path" ]] || return 1
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$path" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1])).get("database", {})
except Exception:
    sys.exit(1)
# Supports a direct dsn, or individual fields
if d.get("dsn"):
    print("DSN\t" + d["dsn"]); sys.exit(0)
for k in ("host","port","user","password","dbname","sslmode"):
    if d.get(k) is not None:
        print(k.upper() + "\t" + str(d[k]))
PY
  else
    # Minimal fallback: grep key by key (values are strings or numbers)
    local k
    for k in host port user password dbname sslmode; do
      local v
      v=$(grep -oE "\"$k\"[[:space:]]*:[[:space:]]*(\"[^\"]*\"|[0-9]+)" "$path" 2>/dev/null \
            | head -1 | sed -E "s/.*:[[:space:]]*//; s/^\"//; s/\"$//") || true
      [[ -n "$v" ]] && echo -e "${k^^}\t$v"
    done
  fi
}

apply_config_fields() {
  local key val
  while IFS=$'\t' read -r key val; do
    [[ -z "$key" ]] && continue
    case "$key" in
      DSN)      [[ -z "$DSN" ]] && DSN="$val" ;;
      HOST)     [[ -z "$HOST" ]] && HOST="$val" ;;
      PORT)     [[ -z "$PORT" ]] && PORT="$val" ;;
      USER)     [[ -z "$USER" ]] && USER="$val" ;;
      PASSWORD) [[ -z "$DBPASS" ]] && DBPASS="$val" ;;
      DBNAME)   [[ -z "$DBNAME" ]] && DBNAME="$val" ;;
      SSLMODE)  [[ -z "$SSLMODE" ]] && SSLMODE="$val" ;;
    esac
  done
}


# ---- Collect the new password -------------------------------------------------
if [[ -z "$NEWPASS" ]]; then
  read -r -s -p "Enter new password (username is fixed as ARTEX): " NEWPASS; echo >&2
  [[ -n "$NEWPASS" ]] || die "password cannot be empty"
  read -r -s -p "Enter again to confirm: " NEWPASS2; echo >&2
  [[ "$NEWPASS" == "$NEWPASS2" ]] || die "the two entries do not match"
fi
[[ -n "$NEWPASS" ]] || die "password cannot be empty"
# Same minimum as the server (minPasswordRunes in server/auth.go), counted in
# characters like the server: UTF-8 bytes minus continuation bytes, whatever the locale.
NEWPASS_CHARS=$(printf '%s' "$NEWPASS" | LC_ALL=C tr -d '\200-\277' | wc -c)
(( NEWPASS_CHARS >= 12 )) || die "password must be at least 12 characters"

# Hand the password to psql via environment variable (read with \getenv, never in argv/ps)
export ARTEX_RESET_NEWPASS="$NEWPASS"

# Generate bcrypt in-database and upsert the hash and the password version in one
# transaction. The password is auto-escaped with :'newpw'. CREATE EXTENSION is
# idempotent; if the database role lacks permission to create extensions it errors
# here (see the hint in the run failure branch below).
SQL=$(cat <<SQL
\\set ON_ERROR_STOP on
\\getenv newpw ARTEX_RESET_NEWPASS
CREATE EXTENSION IF NOT EXISTS pgcrypto;
BEGIN;
INSERT INTO settings(key, value)
VALUES ('$PASS_KEY', crypt(:'newpw', gen_salt('bf', $BCRYPT_COST)))
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now();
-- Login reads the password from the ARTEX row of users (#790): move the hash
-- there. On a database without the users table yet (before migration 0029)
-- the setting stays; the server moves it at its next start. The row is
-- written before the version, in the order the server locks them.
DO \$\$
BEGIN
  IF to_regclass('users') IS NOT NULL THEN
    UPDATE users SET password_hash = s.value, updated_at = now()
    FROM settings s
    WHERE s.key = '$PASS_KEY' AND lower(users.username) = 'artex';
    IF NOT FOUND THEN
      RAISE EXCEPTION 'user ARTEX is missing from the users table';
    END IF;
    DELETE FROM settings WHERE key = '$PASS_KEY';
  END IF;
END
\$\$;
INSERT INTO settings(key, value)
VALUES ('$VERSION_KEY', '1')
ON CONFLICT (key) DO UPDATE
SET value = (settings.value::bigint + 1)::text, updated_at = now();
-- Sign out every session of the account (#790). Skipped on a database that
-- has no user_sessions table yet (before migration 0029).
DO \$\$
BEGIN
  IF to_regclass('user_sessions') IS NOT NULL THEN
    UPDATE user_sessions SET revoked_at = now()
    WHERE revoked_at IS NULL
      AND user_id IN (SELECT id FROM users WHERE lower(username) = 'artex');
  END IF;
END
\$\$;
COMMIT;
SQL
)

# ---- Execute ------------------------------------------------------------------
# Connection info priority: command line > --dsn/$ARTEX_PG_DSN > config.json
if [[ -z "$DSN" && -z "$HOST$USER$DBNAME" ]]; then
  [[ -n "${ARTEX_PG_DSN:-}" ]] && DSN="$ARTEX_PG_DSN"
fi
if [[ -z "$DSN" && -z "$HOST$USER$DBNAME" ]]; then
  cfg="${CONFIG:-config.json}"
  if [[ -f "$cfg" ]]; then
    info "reading database config from $cfg"
    apply_config_fields < <(read_config_json "$cfg")
  fi
fi


declare -a PSQL_ARGS=()
if [[ -n "$DSN" ]]; then
  PSQL_ARGS=("$DSN")
  target="$DSN"
else
  [[ -n "$USER"   ]] || die "missing database user (-U) or a valid config.json/DSN"
  [[ -n "$DBNAME" ]] || die "missing database name (-d) or a valid config.json/DSN"
  HOST="${HOST:-127.0.0.1}"; PORT="${PORT:-5432}"; SSLMODE="${SSLMODE:-disable}"
  PSQL_ARGS=(-h "$HOST" -p "$PORT" -U "$USER" -d "$DBNAME")
  [[ -n "$SSLMODE" ]] && export PGSSLMODE="$SSLMODE"
  [[ -n "$DBPASS" ]] && export PGPASSWORD="$DBPASS"
  target="$USER@$HOST:$PORT/$DBNAME"
fi

info "target database: $target"
if [[ "$ASSUME_YES" -ne 1 ]]; then
  read -r -p "Reset the ARTEX password in this database? [y/N] " ans
  [[ "$ans" == "y" || "$ans" == "Y" ]] || die "cancelled"
fi

if ! printf '%s\n' "$SQL" | psql "${PSQL_ARGS[@]}" -v ON_ERROR_STOP=1 -q >/dev/null; then
  die "write failed. If it reports a pgcrypto permission/missing error, use a role allowed to create extensions, or run CREATE EXTENSION pgcrypto manually first."
fi


unset ARTEX_RESET_NEWPASS
echo "✓ ARTEX admin password has been reset. Restart ARTEX, then log in with username ARTEX and the new password. Sessions from before the restart stop working."
