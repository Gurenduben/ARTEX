#!/usr/bin/env bash
# Backup the ARTEX database (and optionally the data directory) with rotation.
#
# Usage:
#   scripts/backup.sh [--with-data] [--keep N] [--output-dir DIR]
#
#   --with-data    also archive the data/ directory (worker artifacts,
#                  evidence, skills state) as a tar.gz
#   --keep N       number of db dumps to keep (default 14; data archives rotate
#                  to the same count)
#   --output-dir   where to write (default backups/, relative to the repo root)
#
# Native deployment (no Docker): the dump runs with the host's pg_dump
# against ARTEX_PG_DSN when set, else the database fields in config.json,
# else ARTEX_PG_HOST/PORT/USER/PASSWORD/DBNAME (defaults 127.0.0.1:5432
# artex/artex — the termux-install.sh cluster on Termux). pg_dump comes
# from the postgresql package (`pkg install postgresql` on Termux).
# Restore into an empty database:
#   gunzip -c backups/artex-db-<ts>.sql.gz | psql "$ARTEX_PG_DSN"
# (or psql -h 127.0.0.1 -U artex -d artex with the termux-install.sh cluster).
set -euo pipefail
cd "$(dirname "$0")/.."

usage() { sed -n '2,24p' "$0" | sed -E 's/^# ?//'; }

KEEP=14
OUTPUT_DIR="backups"
WITH_DATA=0
while [ $# -gt 0 ]; do
  case "$1" in
    --keep) KEEP="${2:?}"; shift 2 ;;
    --output-dir) OUTPUT_DIR="${2:?}"; shift 2 ;;
    --with-data) WITH_DATA=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done
# 0* rejects 0, which would make prune delete the dump this run just wrote, and
# leading zeros, which $((KEEP + 1)) would read as octal.
case "$KEEP" in (*[!0-9]*|''|0*) echo "--keep must be a positive integer" >&2; exit 2 ;; esac

command -v pg_dump >/dev/null 2>&1 || { echo "pg_dump not found: install PostgreSQL client tools (Termux: pkg install postgresql)" >&2; exit 1; }

# Connection resolution: ARTEX_PG_DSN > config.json fields > ARTEX_PG_* env.
json_get() { # key -> value (simple string/number fields only)
  grep -o "\"$1\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" config.json 2>/dev/null | head -n1 \
    | sed -E 's/^[^:]*:[[:space:]]*"([^"]*)"$/\1/'
}
PG_DUMP_ARGS=()
if [ -n "${ARTEX_PG_DSN:-}" ]; then
  PG_DUMP_ARGS=("$ARTEX_PG_DSN")
elif [ -f config.json ]; then
  PGHOST_VAL="$(json_get host)";        [ -n "$PGHOST_VAL" ] || PGHOST_VAL="127.0.0.1"
  PGPORT_VAL="$(grep -o '"port"[[:space:]]*:[[:space:]]*[0-9]*' config.json | head -n1 | grep -o '[0-9]*$')"
  PGUSER_VAL="$(json_get user)";        [ -n "$PGUSER_VAL" ] || PGUSER_VAL="artex"
  PGDATABASE_VAL="$(json_get dbname)";  [ -n "$PGDATABASE_VAL" ] || PGDATABASE_VAL="artex"
  PGPASSWORD_VAL="$(json_get password)"
  [ -n "$PGPASSWORD_VAL" ] && export PGPASSWORD="$PGPASSWORD_VAL"
  PG_DUMP_ARGS=(-h "$PGHOST_VAL" -p "${PGPORT_VAL:-5432}" -U "$PGUSER_VAL" -d "$PGDATABASE_VAL")
else
  PG_DUMP_ARGS=(-h "${ARTEX_PG_HOST:-127.0.0.1}" -p "${ARTEX_PG_PORT:-5432}" -U "${ARTEX_PG_USER:-artex}" -d "${ARTEX_PG_DBNAME:-artex}")
  [ -n "${ARTEX_PG_PASSWORD:-}" ] && export PGPASSWORD="$ARTEX_PG_PASSWORD"
fi

mkdir -p "$OUTPUT_DIR"
TS=$(date -u +%Y%m%dT%H%M%SZ)
DB_OUT="$OUTPUT_DIR/artex-db-$TS.sql.gz"
if [ -e "$DB_OUT" ]; then
  echo "refusing to overwrite $DB_OUT" >&2
  exit 1
fi

if ! pg_dump "${PG_DUMP_ARGS[@]}" | gzip > "$DB_OUT"; then
  rm -f "$DB_OUT"
  echo "pg_dump failed (is PostgreSQL running and reachable at the configured address?)" >&2
  exit 1
fi
gzip -t "$DB_OUT"
echo "wrote $DB_OUT ($(du -h "$DB_OUT" | cut -f1))"

if [ "$WITH_DATA" -eq 1 ]; then
  DATA_OUT="$OUTPUT_DIR/artex-data-$TS.tar.gz"
  # Unreadable files under data/ make tar exit 2. Fail loudly rather than
  # ship a partial archive.
  if ! tar -czf "$DATA_OUT" data 2>"$OUTPUT_DIR/.tar.err"; then
    rm -f "$DATA_OUT"
    echo "data archive failed (unreadable files under data/?):" >&2
    head -5 "$OUTPUT_DIR/.tar.err" >&2
    rm -f "$OUTPUT_DIR/.tar.err"
    exit 1
  fi
  rm -f "$OUTPUT_DIR/.tar.err"
  echo "wrote $DATA_OUT ($(du -h "$DATA_OUT" | cut -f1))"

  # A dump without the key files cannot restore encrypted secrets (and
  # jwt.key keeps existing sessions): archive both from the key directory
  # (ARTEX_JWT_KEY_DIR, else the checkout root where Termux runs leave them).
  KEY_DIR="${ARTEX_JWT_KEY_DIR:-.}"
  KEY_FILES=()
  for k in secret.key jwt.key; do
    [ -f "$KEY_DIR/$k" ] && KEY_FILES+=("$k")
  done
  if [ "${#KEY_FILES[@]}" -gt 0 ]; then
    KEY_OUT="$OUTPUT_DIR/artex-keys-$TS.tar.gz"
    tar -czf "$KEY_OUT" -C "$KEY_DIR" "${KEY_FILES[@]}"
    echo "wrote $KEY_OUT ($(du -h "$KEY_OUT" | cut -f1)) — keep it with the dump"
  else
    echo "warning: no secret.key/jwt.key in $KEY_DIR — encrypted secrets in this dump will be unrestorable without them" >&2
  fi
fi

prune() {
  ls -1t "$OUTPUT_DIR"/$1 2>/dev/null | tail -n +$((KEEP + 1)) | while IFS= read -r old; do
    echo "pruning $old"
    rm -f "$old"
  done
}
prune 'artex-db-*.sql.gz'
[ "$WITH_DATA" -eq 1 ] && prune 'artex-data-*.tar.gz'
echo "backup complete ($KEEP newest kept)"
