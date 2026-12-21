#!/data/data/com.termux/files/usr/bin/bash
# ARTEX installer for Termux (Android) — no Docker.
#
# This fork deploys only under Termux (no Docker), so this script
# provisions everything the deployment needs, natively:
#   * PostgreSQL from Termux packages (initdb cluster under $HOME),
#   * a config.json pointing the binary at it on 127.0.0.1,
#   * the single-binary build (embedded Next.js UI) via ./build.sh.
# Agent commands then run locally under `sandbox=off` (the Termux default);
# see TERMUX.md for what that does and does not protect.
#
# The script is idempotent: an existing PostgreSQL cluster, config.json and
# data/ are kept and only the binary is rebuilt, so `./install.sh` on
# Termux and updates (`git pull` + re-run) land here too.
#
# Environment knobs:
#   ARTEX_PGDATA              PostgreSQL cluster directory (default ~/artex-pgdata)
#   ARTEX_PG_PORT             PostgreSQL port (default 5432)
#   ARTEX_TERMUX_PG_USER      PostgreSQL role to create (default artex)
#   ARTEX_TERMUX_PG_DB        PostgreSQL database to create (default artex)
#   ARTEX_TERMUX_TOOLS=1      also install the agent toolset (pinned recon
#                             binaries + sqlmap + Termux packages)
#   ARTEX_SKIP_FRONTEND=1     reuse server/webui/dist instead of rebuilding
#                             the UI (e.g. built on another machine)
#   ARTEX_SKIP_NPM_CI=1       skip `npm ci` during the frontend build
set -euo pipefail
cd "$(cd "$(dirname "$0")" && pwd)"

info() { printf '\033[36m[*]\033[0m %s\n' "$*"; }
ok() { printf '\033[32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[!]\033[0m %s\n' "$*" >&2; }
die() { printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

# Termux-only script; fail early with a pointer instead of a pkg-shaped error.
case "${PREFIX:-}" in
  */com.termux/*) ;;
  *)
    if [ -z "${TERMUX_VERSION:-}" ]; then
      die "termux-install.sh runs inside Termux on Android; on a workstation use ./install.sh (see INSTALL.md)"
    fi
    ;;
esac

PGDATA="${ARTEX_PGDATA:-$HOME/artex-pgdata}"
PGPORT="${ARTEX_PG_PORT:-5432}"
PGUSER_NAME="${ARTEX_TERMUX_PG_USER:-artex}"
PGDB_NAME="${ARTEX_TERMUX_PG_DB:-artex}"
TOOLS_DIR="$HOME/.local/bin"

# ── Packages ─────────────────────────────────────────────────────────────────
info "Installing Termux packages (Go, Node.js, PostgreSQL, build helpers)"
pkg update || warn "pkg update failed; continuing with the cached package lists"
if ! pkg install -y golang nodejs git curl ca-certificates postgresql rsync; then
  die "package install failed; check the network and retry (search with: pkg search postgresql)"
fi
for cmd in go node npm rsync initdb pg_ctl psql; do
  command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' not found after pkg install; try: pkg install golang nodejs postgresql"
done
ok "Toolchain ready: $(go version), $(node --version), $(postgres --version | head -n1)"

# Architecture for the on-device build (phones are arm64; emulators x86_64).
case "$(uname -m)" in
  aarch64|arm64) GOARCH=arm64 ;;
  x86_64|amd64) GOARCH=amd64 ;;
  *) die "unsupported machine architecture: $(uname -m)" ;;
esac

# ── PostgreSQL (skipped when a database is already configured) ───────────────
start_postgres() {
  if pg_isready -h 127.0.0.1 -p "$PGPORT" >/dev/null 2>&1; then
    return 0
  fi
  # -k keeps the Unix socket inside the cluster dir: Termux's compiled-in
  # socket directory ($PREFIX/var/run/...) may not exist. The app connects
  # over TCP loopback either way.
  pg_ctl -D "$PGDATA" -l "$PGDATA.log" -w -o "-h 127.0.0.1 -p $PGPORT -k $PGDATA" start
}

if [ -n "${ARTEX_PG_DSN:-}" ]; then
  ok "ARTEX_PG_DSN is set: using that database, no local PostgreSQL provisioned"
elif [ -f config.json ]; then
  ok "config.json already exists: keeping it (database provisioning unchanged)"
else
  if [ "$(id -u)" -eq 0 ]; then
    warn "running as root: PostgreSQL refuses to run as root. Re-run from a normal Termux session (not a rooted 'su' shell), or set ARTEX_PG_DSN to an external database."
  fi
  if [ ! -f "$PGDATA/PG_VERSION" ]; then
    info "Initialising PostgreSQL cluster in $PGDATA (trust auth on loopback: this is a single-user device setup)"
    mkdir -p "$PGDATA"
    # --auth=trust: the cluster only ever listens on 127.0.0.1 (see -h), and
    # Termux has one OS user; a password would only be stored in config.json.
    initdb -D "$PGDATA" --auth=trust --encoding=UTF8
  else
    ok "PostgreSQL cluster already exists in $PGDATA"
  fi
  start_postgres || die "PostgreSQL did not start; see the log: tail -n 50 \"$PGDATA.log\""

  if [ "$(psql -h 127.0.0.1 -p "$PGPORT" -d postgres -tAc "SELECT 1 FROM pg_roles WHERE rolname='$PGUSER_NAME'")" != "1" ]; then
    info "Creating PostgreSQL role '$PGUSER_NAME'"
    createuser -h 127.0.0.1 -p "$PGPORT" --superuser "$PGUSER_NAME"
  fi
  if [ "$(psql -h 127.0.0.1 -p "$PGPORT" -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname='$PGDB_NAME'")" != "1" ]; then
    info "Creating PostgreSQL database '$PGDB_NAME'"
    createdb -h 127.0.0.1 -p "$PGPORT" -O "$PGUSER_NAME" "$PGDB_NAME"
  fi

  info "Writing config.json (127.0.0.1:$PGPORT, database '$PGDB_NAME')"
  cat > config.json <<EOF
{
  "database": {
    "host": "127.0.0.1",
    "port": $PGPORT,
    "user": "$PGUSER_NAME",
    "password": "",
    "dbname": "$PGDB_NAME",
    "sslmode": "disable"
  }
}
EOF
  chmod 600 config.json
fi

# ── Optional agent toolset ───────────────────────────────────────────────────
# The upstream server worker image bundled these; on Termux the agent's Bash runs in
# Termux itself, so make the same tools reachable on PATH. Versions and
# SHA-256 digests are the pinned upstream release values (mirroring the
# upstream Dockerfile pins) — keep them in sync when bumping versions.
if [ "${ARTEX_TERMUX_TOOLS:-0}" = "1" ]; then
  info "Installing the optional agent toolset into $TOOLS_DIR"
  pkg install -y unzip python || warn "unzip/python install failed; pinned downloads below need unzip"
  for p in ripgrep jq dnsutils nmap whois netcat-openbsd; do
    pkg install -y "$p" || warn "optional package '$p' unavailable, skipping"
  done

  mkdir -p "$TOOLS_DIR"
  case "$GOARCH" in
    arm64) PD_ARCH=arm64; FFUF_ARCH=arm64; DALFOX_ARCH=aarch64
           NUCLEI_SUM=8044e3d9768ba0a744b2872c1a87e813006f013da97ca9f50f7661a4203bec07
           HTTPX_SUM=fd7b123c1dfbc3d69f19f524e4eebcd6ec06b9a6cbd56813c76f11645197331e
           SUBFINDER_SUM=24913d49dddc1d3a5e99a4a7580da5be980959b9415b96f52c4f7f4124392190
           KATANA_SUM=80e269210727a855511ffac8dfb01297b2344742acec71a35e8ba4a67a90f0f2
           FFUF_SUM=e2d712615d53da797ee929006e41f2df5a7960a5353133db9c150ddaa22ae4e8
           DALFOX_SUM=fd56b0b7da2d06868cd73b504f41d21314629feffcd5bdc97718db1c9dd2fa70 ;;
    amd64) PD_ARCH=amd64; FFUF_ARCH=amd64; DALFOX_ARCH=x86_64
           NUCLEI_SUM=ea63d4ae232808cd7c6bc00d0142428e231fab59dae01042246097d195835ab6
           HTTPX_SUM=9d8439e8b6c9aa7d1e2314817a392e00d5178da3af5652f7475f88868f418f76
           SUBFINDER_SUM=a39c3e5c7a26ef3c430915c4d6cbf7716a00f26769a75e9405aba796142eba37
           KATANA_SUM=cb027ae99d0757061b70c07a15c7a80f62c5a535ab52c4a329f80c4b0a7309d2
           FFUF_SUM=b2a3c725fcb9da175159682f54d6e9149f2905b00d84d155e7efc5d599975ceb
           DALFOX_SUM=c11cfd2f8261973f0a2a2a1eba5a147ce77712a29acfa6343f9847fb8bb7eca2 ;;
  esac

  fetch_tool() { # asset-url name want-sha256
    local url="$1" name="$2" want="$3" tmp
    tmp="$(mktemp -d)"
    if ! curl -fsSL --retry 3 "$url" -o "$tmp/asset" \
       || [ "$(sha256sum "$tmp/asset" | cut -d' ' -f1)" != "$want" ]; then
      warn "download/checksum failed for $name ($url); skipping"
      rm -rf "$tmp"; return 0
    fi
    case "$url" in
      *.zip) unzip -q -o "$tmp/asset" -d "$tmp/x" ;;
      *)     mkdir -p "$tmp/x"; tar -xzf "$tmp/asset" -C "$tmp/x" ;;
    esac
    if ! find "$tmp/x" -type f -name "$name" -exec install -m 0755 {} "$TOOLS_DIR/" \; ; then
      warn "$name not found inside its archive; skipping"
    elif [ -x "$TOOLS_DIR/$name" ]; then
      ok "installed $name"
    fi
    rm -rf "$tmp"
  }
  gh="https://github.com"
  fetch_tool "$gh/projectdiscovery/nuclei/releases/download/v3.11.1/nuclei_3.11.1_linux_${PD_ARCH}.zip" nuclei "$NUCLEI_SUM"
  fetch_tool "$gh/projectdiscovery/httpx/releases/download/v1.12.0/httpx_1.12.0_linux_${PD_ARCH}.zip" httpx "$HTTPX_SUM"
  fetch_tool "$gh/projectdiscovery/subfinder/releases/download/v2.17.0/subfinder_2.17.0_linux_${PD_ARCH}.zip" subfinder "$SUBFINDER_SUM"
  fetch_tool "$gh/projectdiscovery/katana/releases/download/v1.8.0/katana_1.8.0_linux_${PD_ARCH}.zip" katana "$KATANA_SUM"
  fetch_tool "$gh/ffuf/ffuf/releases/download/v2.3.0/ffuf_2.3.0_linux_${FFUF_ARCH}.tar.gz" ffuf "$FFUF_SUM"
  fetch_tool "$gh/hahwul/dalfox/releases/download/v3.2.4/dalfox-v3.2.4-linux-${DALFOX_ARCH}-musl.tar.gz" dalfox "$DALFOX_SUM"

  if [ -d "$HOME/.local/share/sqlmap/.git" ]; then
    git -C "$HOME/.local/share/sqlmap" fetch --quiet --depth 1 origin tag 1.9.9 \
      && git -C "$HOME/.local/share/sqlmap" checkout --quiet 1.9.9 \
      || warn "sqlmap update failed; keeping the existing checkout"
  else
    git clone --quiet --depth 1 --branch 1.9.9 https://github.com/sqlmapproject/sqlmap "$HOME/.local/share/sqlmap" \
      || warn "sqlmap clone failed; skipping"
  fi
  # Same pin as upstream: tag 1.9.9 must be this exact commit.
  SQLMAP_COMMIT=cceda39208b5aad478de2c3f731df4239d9881f6
  if [ -f "$HOME/.local/share/sqlmap/sqlmap.py" ]; then
    if [ "$(git -C "$HOME/.local/share/sqlmap" rev-parse HEAD 2>/dev/null)" != "$SQLMAP_COMMIT" ]; then
      warn "sqlmap checkout is not the pinned commit $SQLMAP_COMMIT; not linking it"
    else
      ln -sf "$HOME/.local/share/sqlmap/sqlmap.py" "$TOOLS_DIR/sqlmap"
      ok "installed sqlmap (pinned commit verified)"
    fi
  fi
  ok "Optional toolset done (termux-run.sh puts $TOOLS_DIR on PATH)"
fi

# ── Build the single binary ──────────────────────────────────────────────────
# android/<arch> with CGO_ENABLED=0 (build.sh sets it): a pure-Go binary
# built for the same OS target as Termux's own Go toolchain. Do NOT use
# GOOS=linux here: linux/arm64 Go binaries fault at startup on the Android
# kernel (vdso/auxv ABI mismatch — fatal signal in the Go runtime).
info "Building ARTEX for android/$GOARCH (frontend build included unless ARTEX_SKIP_FRONTEND=1)"
ARTEX_TARGET_OS=android ARTEX_TARGET_ARCH="$GOARCH" ARTEX_OUTPUT="$PWD/artex" ARTEX_COMPRESS=off ./build.sh
[ -x ./artex ] || die "build produced no ./artex binary"
ok "Built ./artex ($(du -h ./artex | cut -f1))"

cat <<EOF

ARTEX is installed. Start it with:

    ./termux-run.sh

then open http://127.0.0.1:8787 in the browser on this device and paste
the one-time setup token from the startup log into /setup. To reach it
from a computer instead:  adb forward tcp:8787 tcp:8787
(or set ARTEX_TERMUX_ADDR=0.0.0.0 — see TERMUX.md before exposing the port).
EOF
