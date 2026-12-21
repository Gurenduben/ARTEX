# Install ARTEX

This fork deploys **natively on Termux (Android)** — no Docker, no
containers, no root. PostgreSQL comes from Termux packages, the binary
is built on-device with the web UI embedded, and agent commands run
locally in Termux (`sandbox=off` is the default; see the security note
in [TERMUX.md](TERMUX.md) — read it before pointing tasks at anything).
On a workstation the same native build works against an existing
PostgreSQL (`./install.sh` outside Termux).

| Path | Needs | Use it when |
| --- | --- | --- |
| Termux (recommended) | Termux with `pkg` (Go, Node.js, PostgreSQL) — no Docker, no root | Running ARTEX on a phone/tablet; see [TERMUX.md](TERMUX.md) |
| Native build | Go 1.26, Node 22, an existing PostgreSQL | You cannot run Termux but want the single binary without containers |

You need an LLM API key for exploration, but the console starts without
one and you can add it later in the UI (**System → LLM**, or
`ANTHROPIC_API_KEY` / `OPENAI_API_KEY` in the environment).

## Requirements

- Termux from [F-Droid](https://f-droid.org/packages/com.termux/) or
  [GitHub](https://github.com/termux/termux-app/releases) (the Play
  Store build is years behind and may lack current packages).
- Network access for `pkg install` and the first builds (Go modules,
  npm registry); a few hundred MB of free RAM for the one-time frontend
  build on-device.
- Ports 8787 (console) and 8788 (recording proxy) free on the device.

## Option 1: Termux install script (recommended)

```bash
pkg install git
git clone https://github.com/Gurenduben/ARTEX.git
cd ARTEX
./termux-install.sh
```

(`./install.sh` inside Termux delegates to `termux-install.sh`.)

The installer `pkg install`s Go, Node.js and PostgreSQL, initialises a
PostgreSQL cluster in `~/artex-pgdata` listening on `127.0.0.1` only,
creates the `artex` role/database, writes a matching `config.json`, and
builds `./artex` with `./build.sh`. It is idempotent — an existing
cluster, `config.json` and `data/` are kept — so re-running it after
`git pull` is also the update path. Set `ARTEX_PG_DSN` (or keep an
existing `config.json`) to use an external PostgreSQL instead and skip
local provisioning. Add `ARTEX_TERMUX_TOOLS=1` to also install the
optional agent toolset (nuclei, httpx, subfinder, katana, ffuf, dalfox,
sqlmap, plus Termux packages).

## Run

```bash
./termux-run.sh
```

This starts the local PostgreSQL cluster if needed, takes a
`termux-wake-lock` when Termux:API is installed, and runs `./artex`
under the `start.sh` supervisor. Open <http://127.0.0.1:8787> in the
browser on the device; `/setup` asks for the one-time setup token
printed at startup:

```bash
grep "Setup token" artex.log    # when started with nohup ./termux-run.sh >artex.log 2>&1 &
```

To reach the console from a computer: `adb forward tcp:8787 tcp:8787`,
then open <http://localhost:8787> there. Binding all interfaces
(`./termux-run.sh -addr 0.0.0.0:8787`) exposes the console to the whole
network — only do that behind a firewall/VPN; the setup token protects
only the first-run claim. Keep Termux exempt from Android battery
optimisation if you leave it running in the background (see
TERMUX.md).

Check it is up:

```bash
curl -sS http://127.0.0.1:8787/api/health   # {"ok":true}
```

## Option 2: native build outside Termux

Requires Go 1.26, Node.js ≥ 20.9 (22 recommended) and a reachable
PostgreSQL; there is no container stack in this fork.

```bash
git clone https://github.com/Gurenduben/ARTEX.git
cd ARTEX
# point the binary at your PostgreSQL (see config.example.json), e.g.:
export ARTEX_PG_DSN=postgres://artex:secret@127.0.0.1:5432/artex?sslmode=disable
./install.sh            # builds ./artex (frontend embedded)
./start.sh
```

`install.sh` writes a `config.json` from `ARTEX_PG_*` variables when
neither `ARTEX_PG_DSN` nor a `config.json` exists. Agent commands run
locally (`sandbox=off` default) with the degraded-isolation banner on
non-Linux-root hosts.

## Updating

```bash
cd ARTEX && git pull
./termux-install.sh     # Termux; elsewhere: ./update.sh
./termux-run.sh         # restart to pick up the new binary
```

No manual DB migration is needed — ARTEX re-runs its idempotent schema
on startup. `config.json`, `data/`, `keys/` and the PostgreSQL cluster
are untouched by updates.

## Troubleshooting

### `http://127.0.0.1:8787` does not answer

1. Read the startup output of `./termux-run.sh` (setup-token line and
   any `[config]` errors are printed there; backgrounded runs log to
   `artex.log`).
2. `curl -sS http://127.0.0.1:8787/api/health` on the device must
   return `{"ok":true}`. If the port is taken, pick others:
   `./termux-run.sh -addr 127.0.0.1:8789 -proxy 127.0.0.1:8790`.
3. PostgreSQL not started? `tail -n 50 ~/artex-pgdata.log`. A
   rooted-`su` shell is the usual cause (PostgreSQL refuses to run as
   root) — use a normal Termux session or set `ARTEX_PG_DSN` to an
   external database.

### The frontend build is killed or fails

On low-RAM devices the one-time Next.js build can be OOM-killed: lower
Node's heap (`NODE_OPTIONS=--max-old-space-size=2048`), or build the UI
on a computer, copy the checkout (with `server/webui/dist`) over, and
re-run with `ARTEX_SKIP_FRONTEND=1`.

### `go: downloading …` hangs

Module downloads need `proxy.golang.org`; `pkg` needs the Termux
repositories. Re-run once on a network that allows both.

Full details — environment knobs, agent tools, keeping ARTEX alive
under Android battery management, and the security model — are in
[TERMUX.md](TERMUX.md).
