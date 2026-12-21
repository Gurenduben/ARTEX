# ARTEX on Termux (Android, no Docker)

This fork deploys **only** natively on a phone or tablet under
[Termux](https://termux.dev) — no Docker daemon, no containers, no root.
The trade is explicit: the container sandbox that isolates agent
commands on a server cannot exist on stock Android, so agent commands
execute locally in Termux itself (`ARTEX_SANDBOX=off` is the default
everywhere in this fork, with the loud degraded-mode banner). Everything
else — the web console, the planner and worker agents, traffic
recording, findings with evidence — is the same single binary. The
Docker deployment (Dockerfiles, Compose files, Helm chart) has been
removed from this fork; setting `ARTEX_SANDBOX=required` with an
externally-run `artex-runner` remains possible in code but is not part
of the shipped deployment.

| Piece | Termux-only deployment |
| --- | --- |
| PostgreSQL | Termux `postgresql` package, cluster in `~/artex-pgdata` |
| Agent sandbox | **none** — local execution as your Termux user (`sandbox=off`, the default) |
| Agent identity | your Termux app uid (Android has only one; no privilege drop) |
| Shared browser / Playwright | not available (no Chromium build for Termux) |
| Recon tools | Termux packages + optional pinned downloads (`ARTEX_TERMUX_TOOLS=1`) |

> **Security, plainly:** with `sandbox=off`, a prompt-injected or runaway
> agent command runs with your Termux user's rights: it can read ARTEX's
> keys, `config.json` (database credentials) and data, and anything else
> in your Termux home. That is acceptable for a personal device you
> control and point at targets you own; it is **not** a multi-user or
> hostile-target hardened deployment. Keep the console bound to
> loopback (the default), don't expose the port, and don't run tasks
> against targets you don't trust with shell access to your phone. The
> target gate, intercept rules and scope allowlists still apply to the
> tools' own traffic — they just can't contain a compromised shell.

## Install

Use Termux from [F-Droid](https://f-droid.org/packages/com.termux/) or
[GitHub](https://github.com/termux/termux-app/releases) (the Play Store
build is years behind and may lack current packages). Then, in Termux:

```bash
pkg install git
git clone https://github.com/Gurenduben/ARTEX.git
cd ARTEX
./termux-install.sh
```

(`./install.sh` on Termux does the same thing — it hands off to
`termux-install.sh`.)

The installer:

1. `pkg install`s Go, Node.js, git, curl, rsync and PostgreSQL;
2. initialises a PostgreSQL cluster in `~/artex-pgdata` (trust auth, but
   listening on `127.0.0.1` only), creates the `artex` role/database and
   writes a matching `config.json` (skipped if you already have a
   `config.json` or set `ARTEX_PG_DSN`);
3. builds the single binary with `./build.sh` — a pure-Go
   `android/arm64` executable with the Next.js UI embedded. The first
   build compiles the frontend (`npm ci` + static export) and can take
   a while and a few hundred MB of RAM on-device. The frontend step
   uses webpack on Android — Next.js 16's default Turbopack has no
   android/arm64 native bindings and aborts there — so expect it to be
   slower than a desktop build.

Useful knobs:

| Variable | Effect |
| --- | --- |
| `ARTEX_TERMUX_TOOLS=1` | also install the agent toolset: ripgrep/jq/nmap/dnsutils/whois/netcat from Termux packages, plus checksum-verified nuclei, httpx, subfinder, katana, ffuf, dalfox and sqlmap into `~/.local/bin` (pinned versions/digests kept in `termux-install.sh`; the binaries are the upstream `linux_arm64` builds, which run under Termux) |
| `ARTEX_SKIP_FRONTEND=1` | reuse an existing `server/webui/dist` instead of building the UI on-device (build it on a computer, copy the checkout over) |
| `ARTEX_SKIP_NPM_CI=1` | skip `npm ci` in the frontend build (web/node_modules already present) |
| `ARTEX_PGDATA`, `ARTEX_PG_PORT` | cluster directory / port (defaults `~/artex-pgdata`, `5432`) |
| `ARTEX_TERMUX_PG_USER`, `ARTEX_TERMUX_PG_DB` | role/database to create (defaults `artex`) |
| `NODE_OPTIONS=--max-old-space-size=4096` | raise Node's heap if the frontend build is OOM-killed on a low-RAM device |

## Run

```bash
./termux-run.sh
```

This starts the local PostgreSQL cluster if it isn't answering yet,
takes a `termux-wake-lock` when Termux:API is installed, and runs
`./artex` under the `start.sh` supervisor (crash → restart with
backoff; Ctrl-C stops cleanly). Defaults:

- console: `http://127.0.0.1:8787` — open it in the Android browser on
  the same device, or from a computer with `adb forward tcp:8787 tcp:8787`;
- recording proxy: `127.0.0.1:8788`;
- overrides via `ARTEX_TERMUX_ADDR` / `ARTEX_TERMUX_PROXY` env vars or
  plain artex flags after the script name, e.g.
  `./termux-run.sh -addr 0.0.0.0:8787`.

First visit: `/setup` asks for the one-time setup token printed in the
startup log — Ctrl-C, look for `Setup token` in the output, or if you
background it (`nohup ./termux-run.sh >artex.log 2>&1 &`):
`grep "Setup token" artex.log`. Then choose the console password and
add your LLM provider key under **System → LLM** (or export
`ANTHROPIC_API_KEY` / `OPENAI_API_KEY` before starting).

With `ARTEX_SANDBOX` unset the binary defaults to `off` (local
execution) on every platform in this fork, and on Termux it also skips
the privilege drop and takes the explicit degraded isolation path with
its warning banner, since Android's single app UID cannot isolate agent
processes from the server. `termux-run.sh` sets the same knobs
explicitly so the posture is visible in `ps`.

### Keeping it alive

Android aggressively kills background apps. To keep ARTEX running:
run it in a Termux session you leave open (or under `tmux`, via
`pkg install tmux`), install Termux:API + `pkg install termux-api` for
`termux-wake-lock` (the run script uses it when present), and exempt
Termux from battery optimisation in Android Settings → Apps → Termux →
Battery → Unrestricted.

### Updating

```bash
cd ARTEX
git pull
./termux-install.sh   # idempotent: keeps config.json, data/ and the DB cluster
./termux-run.sh
```

## Agent tools on Termux

With `sandbox=off`, agent `Bash` runs in Termux with your `PATH`
(including `$PREFIX/bin` and `~/.local/bin`), so anything you
`pkg install` is available to the agents. Notes:

- `nmap` works as an unprivileged connect scan (`-sT`); SYN/UDP/OS
  scans need root/raw sockets and will fail unrooted.
- Browser tools (Playwright/Chromium, the shared-browser live view)
  are unavailable — agents will report the browser MCP as failed;
  text/HTTP exploration is unaffected.
- Python packages the agents generate code against install normally
  (`pkg install python` + `pip`), same as on a desktop.
- nuclei's template set is not baked in (that's ~1 GB); on first use
  nuclei downloads it itself, which works because local execution has
  network egress (set `NUCLEI_TEMPLATES_DIR` if you pre-seed them).

## Troubleshooting

- **`http://127.0.0.1:8787` doesn't answer** — check the startup output
  first (the setup-token line and any `[config]` errors are printed
  there). `curl -sS http://127.0.0.1:8787/api/health` should return
  `{"ok":true}` on-device. Port busy? `./termux-run.sh -addr 127.0.0.1:8789 -proxy 127.0.0.1:8790`.
- **PostgreSQL didn't start** — `tail -n 50 ~/artex-pgdata.log`.
  "must be run as the invoking user" / root refusals mean you started
  it from a rooted `su` shell — use a normal Termux session, or set
  `ARTEX_PG_DSN` to an external database and skip the local cluster.
- **`initdb` locale errors** — the installer passes `--encoding=UTF8`;
  if it still complains, `pkg update` and re-run `./termux-install.sh`
  (the cluster is only created once, so fixing the environment first
  matters — delete `~/artex-pgdata` only if it was created broken).
- **Frontend build killed (OOM)** — set
  `NODE_OPTIONS=--max-old-space-size=2048` (or lower, per device), or
  build the UI on a computer and re-run with `ARTEX_SKIP_FRONTEND=1`
  after copying `server/webui/dist` into the checkout.
- **`database holds N encrypted secret(s) but no key is available`** —
  an earlier run encrypted a secret, but its `secret.key` is not in the
  key directory (the checkout root by default). Find it
  (`find ~ -name secret.key`) and copy it to `~/ARTEX/secret.key`
  (mode 0600). If it is truly lost, that one secret is unrecoverable by
  design: clear its `enc:v1:` value (usually `llm_profiles.api_key` or a
  search-key `settings` row) with `psql`, restart, and re-enter it — a
  fresh key is generated. Prevention: keep `secret.key` with the database
  backup (`scripts/backup.sh --with-data` archives it).
- **`go: downloading …` hangs forever** — module downloads need network
  to `proxy.golang.org`; `pkg` packages likewise. Re-run once on Wi-Fi.
- **Setup token lost** — it's only printed at startup for a fresh
  install (before the first account exists); if the console already has
  an account, just log in. A forgotten console password can be reset
  with `./reset-password.sh`, as on any other install.
- **Slow / hot** — expected: a phone SoC also running PostgreSQL and
  agent tools. Lower the worker concurrency in **System → Settings**.

## Your state

`config.json`, `data/`, `keys/` and the PostgreSQL cluster are your
state; back them up like any other install — `scripts/backup.sh` now
dumps natively with `pg_dump` (against `ARTEX_PG_DSN` or `config.json`),
and the task-archive/export features in the UI work unchanged. To move
this data to an ARTEX install on another machine later, dump the
database (`scripts/backup.sh`) and restore it into that install's
PostgreSQL, and copy `data/` and `keys/` alongside — the schema and
on-disk formats are identical. Don't copy the raw cluster directory
between architectures: PostgreSQL data files are machine-format
dependent.
