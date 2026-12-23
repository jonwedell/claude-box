# claude-box

A rootless-[Podman](https://podman.io/) sandbox for running Claude Code
unattended (permission prompts bypassed) without giving it access to your
credentials or host root.

## What it isolates

| Concern | How it's handled |
| --- | --- |
| Home-dir secrets (`~/.ssh`, `~/.aws`, `~/.config/gh`, browser data, …) | Not mounted into the container, so they don't exist inside it. Only `~/git`, Claude's own config (`~/.claude`, plus `~/.claude.json`, `~/.claude-work` or both work dirs depending on the [account](#accounts), and `~/.gitconfig`), two project config files (`~/mailpad.properties`, `~/validator.properties` — see [Home-level config](#home-level-config)), two build caches (`~/.local/share/uv`, the cache subdirs of `~/.cargo` — see [Rust](#rust)) and, when it's mounted on the host, the BMRB share (`~/mnt/BMRB` → `/projects/BMRB`, read-only) are mounted. |
| Passwordless `sudo` / host root | Rootless Podman + a non-root container user (`ubuntu`, UID 1000). There is no `sudo` binary in the image, and even container-root maps to your unprivileged user on the host. |
| File ownership | `--userns=keep-id` maps your host UID 1000 onto the container's UID 1000, so files Claude writes under `~/git` are owned by **you** on the host. Your IDE sees live diffs and edits them with no friction. |
| Network | Unrestricted (exfiltration isn't a concern for these mostly-public repos). |

## Usage

```sh
cd ~/git/<project>
claude-box                 # launch Claude with --dangerously-skip-permissions
claude-box "fix the bug"   # ... with an initial prompt
claude-box bash            # shell inside the sandbox (poke around / debug)
claude-box --rebuild       # rebuild the image (and upgrade Claude Code)
claude-box --personal ...  # this account for this run only (also --work, --work2)
claude-box --ask ...       # re-ask, ignoring the project's saved account
```

`claude-box` refuses to run outside `~/git` so nothing else is ever exposed.

## Accounts

The first launch in a project asks which Claude account to use:

```
claude-box: account for bmrb-extract? w=work s=work2 p=personal (W/S/P: this time only) [w]:
```

| Key | Account | Remembered? |
| --- | --- | --- |
| `w` or Enter | work | yes |
| `s` | work2 (the work login's second organization) | yes |
| `p` | personal | yes |
| `W` | work | no, this run only |
| `S` | work2 | no, this run only |
| `P` | personal | no, this run only |

A remembered choice is used silently on every later launch in that project,
with a one-line `claude-box: work account (saved for bmrb-extract; --ask to
change)` note. A "project" is the top-level directory under `~/git`, so launching
from `~/git/bmrb-extract/src` uses `bmrb-extract`'s choice, and `~/git` itself
counts as one project of its own. For a repo you use with several accounts (like this
one), answer with `W`/`S`/`P` each time and nothing is saved.

Choices live in `~/.config/claude-box/accounts` (`$XDG_CONFIG_HOME` is honoured),
one `<project><TAB><account>` line each. Edit or delete lines there to forget a
choice, or run `claude-box --ask` to be asked again: answering `w`/`s`/`p` replaces
the saved choice, and `W`/`S`/`P` leaves it alone. `--work`, `--work2` or `--personal` uses that
account for one run without asking or saving. Put these flags before any other
args; they combine with `--rebuild`. With no terminal on stdin, the saved choice
still applies, and an unsaved project gets personal. The account in use is
exported into the box as `CLAUDE_ACCOUNT=work|work2|personal`, which the status line
shows as `WORK` / `WORK2` / `PERSONAL`.

- **Personal** is the original setup: `~/.claude` and `~/.claude.json` are
  mounted as always.
- **Work** uses a separate config dir, `~/.claude-work`, mounted at
  `/home/ubuntu/.claude-work` and selected with `CLAUDE_CONFIG_DIR`. Claude keeps
  everything account-specific there: credentials, `.claude.json` (which lives
  inside the dir under `CLAUDE_CONFIG_DIR`), history, transcripts, plugins. The
  first work launch therefore runs Claude's onboarding and `/login`. Sign in with
  the work account; after that the login persists like the personal one.
- **Work2** is the same work account signed in to its second organization, which
  has its own plan and usage limits. A Claude login is tied to one organization, so
  it gets its own config dir, `~/.claude-work2`, with its own credentials and
  `.claude.json`. See [Second work organization](#second-work-organization).

The customizations you want on both accounts (`CLAUDE.md`, `settings.json`, and
`keybindings.json`, `agents/` and `commands/` if they exist) are **relative
symlinks** from `~/.claude-work` back into `../.claude`. The launcher creates
them on each work launch when they're missing, and never touches an existing
entry, so to give work its own copy of something, replace the symlink with a real
file. `~/.claude` stays mounted in work mode so the links resolve in the box (and
so `~/.claude/status-line.py` is still found). Because the links are relative,
`CLAUDE_CONFIG_DIR=~/.claude-work claude` uses the same setup on the host too.
`plugins/` and `skills/` are deliberately not shared: they hold account-synced
content and host-absolute install paths, so each account installs its own (the
plugins enabled in the shared `settings.json` get installed for work too).

### Second work organization

To sign in, switch to the second organization on claude.ai first, then run this and
check that it reports the right `orgName`:

```sh
claude --work2 auth login
claude --work2 auth status
```

Sessions are shared with work: `projects/` (transcripts), `history.jsonl`,
`file-history/`, `paste-cache/`, `tasks/` and `plans/` in `~/.claude-work2` are
relative symlinks into `../.claude-work`, created on each work2 launch when missing.
So `/resume` lists the same sessions under either, and the box mounts both dirs in
work2 mode. Things to know:

- Claude records which organization started a session. Resuming it under the other
  one may ask which account to use, and an organization's policy can forbid it.
- Don't have one session open under both accounts at once: both would append to the
  same transcript. Running-process state (`sessions/`, `daemon/`, `jobs/`) isn't
  shared, so neither side is sure to notice the other.
- `.claude.json` isn't shared, so user-scope MCP servers and folder trust have to be
  set up once more for work2.

### Plain `claude` (outside the box)

`claude-acct` gives the unsandboxed `claude` the same account choice. It's
symlinked into `~/.local/bin` like `claude-box`, and an alias in
`~/.bash_aliases` routes the command through it:

```sh
alias claude="claude-acct"
```

It shares everything with `claude-box`: the prompt (prefixed `claude:`), the
saved choices file, the `--work` / `--work2` / `--personal` / `--ask` flags
and the work config dirs. So a project saved as work in one is work in the other, a single
`/login` per work organization covers both, and since `~/git` sits at the same path
in the box, `/resume` sees sessions from both. For work it exports
`CLAUDE_CONFIG_DIR=~/.claude-work` (or `~/.claude-work2`); for personal it unsets `CLAUDE_CONFIG_DIR`, so
an inherited value can't leak in. Either way it exports `CLAUDE_ACCOUNT` for the
status line, then execs the first real `claude` on `PATH` (skipping itself, so a
`claude` symlink to it can't loop).

Differences from the box:

- It runs anywhere, not only under `~/git`. Outside `~/git` the choice is saved
  under the directory's full path rather than a project name.
- It only asks when stdin and stdout are terminals and the command starts a
  session. `claude -p`, `--version`, `--help` and subcommands (`mcp`, `update`,
  `doctor`, `config`, `plugin`, …) use the saved account, or personal, silently.
- The alias only exists in interactive shells, so scripts, IDE extensions and
  anything else that runs `claude` directly get the stock personal setup. Use
  `command claude` to bypass the alias by hand.

All of this lives in `claude-account`, a bash file both launchers source.

## Updating Claude Code

The image bakes in a specific Claude Code version, so launches are fast and
reproducible — Claude's own auto-updater is disabled (it can't write the
root-owned global install from inside the non-root container anyway, so it
would only warn and try to "repair" itself). To move to the newest release,
just rebuild:

```sh
claude-box --rebuild
```

`--rebuild` asks npm for the current version and passes it as a `CLAUDE_VERSION`
build arg. Because that value changes when a new release exists, only the Claude
layer (near the end of the build) is invalidated — the rebuild is quick, not a
from-scratch image build. A plain `podman build` (no launcher) defaults the arg
to `@latest`.

If the host has no `npm` (or is offline), `--rebuild` instead passes
`--build-arg CLAUDE_CODE_REFRESH=<timestamp>`, which the `Containerfile`
consumes in the npm layer purely to invalidate its cache. Without that, nothing
in the `Containerfile` changes when a new version is published, so every layer
is a cache hit and the box silently keeps the version from the first build —
the rebuild looks like it worked while Claude's UI still asks you to upgrade.

On every launch the launcher does a throttled (once/24h) check against npm and,
if the box is behind, prints a one-line nudge:

```
claude-box: Claude Code 2.1.221 available (box has 2.1.220). Run `claude-box --rebuild` to update.
```

The check is best-effort: it's skipped silently when npm is unavailable or
you're offline, and never blocks or fails the launch.

## Hosts / architecture

Built and used on a **Linux/amd64** host; it also builds and runs on **macOS /
Apple Silicon (arm64)** via `podman machine`, with two differences the
`Containerfile` handles by checking `dpkg --print-architecture`:

| | Linux amd64 | macOS arm64 |
| --- | --- | --- |
| Google Chrome | installed | **skipped** — Google publishes no Linux arm64 build, and Ubuntu's `chromium-browser` is only a snap stub. `chrome-headless` exits 127 with an explanation. |
| Python 2.7 jammy `.deb`s | `archive`/`security.ubuntu.com` | `ports.ubuntu.com/ubuntu-ports` (arm64 and the other ports live there, not on `archive`) |

Everything else — python3.14, node, PHP, PostgreSQL, the build toolchain, uv —
is arch-independent and behaves the same. File ownership works on macOS too:
podman machine maps container UID 1000 back to your macOS UID, so files Claude
writes under `~/git` still show up owned by you.

One macOS-only wrinkle worth knowing about, since the fix looks like a
pointless detour otherwise: the launcher does **not** use `podman run -w "$PWD"`.
On macOS podman pre-creates the workdir as root inside the container's mount
namespace, so that single directory stats as `uid 0` while everything around it
is `uid 1000` — and git then refuses the very repo you're standing in with
`detected dubious ownership`. Instead the launcher passes `CLAUDE_BOX_CWD` and
`box-entry` cds into it, which avoids the anomaly and is a no-op difference on
Linux.

## Python / venvs

The image is **Ubuntu 26.04**, the same release as the Linux host, specifically so `python3.14` lives at
`/usr/bin/python3.14` — the same path the **Linux** host used to create its
venvs. That means `source venv/bin/activate` works unchanged inside the box for
the Flask projects. `python3.14-venv` and `pip` are installed so new venvs can
be created in-container too.

That venv-sharing trick is Linux-only. Each machine has its own `~/git`
checkouts (nothing is shared between them), and on a Mac those working copies
hold **mac-native** venvs: the interpreter is at
`/Library/Frameworks/Python.framework/...` and the wheels are Mach-O
(`macosx-*-universal2`), so the Linux box can't use them — and a venv built
inside the box is equally useless to the macOS host. This is a host-vs-box split
on the same machine, not a cross-machine one. Give the box its own venv under a
different name (e.g. `.venv-box`, gitignored) rather than letting the two fight
over one `.venv`; `uv` handles it cleanly, since `uv run`/`uv sync` rebuild the
environment from `uv.lock` on demand.

### Python 2

Ubuntu dropped Python 2 from its repos after jammy, so `python2.7` (plus `python2`
and `pip2`) is pulled from **jammy** (22.04)'s `.deb`s (from `archive.ubuntu.com`
on amd64, `ports.ubuntu.com` on arm64 — see above) — version
`2.7.18-13ubuntu1.5` — which is patched for OpenSSL 3.0. Both jammy and resolute
(26.04) ship OpenSSL 3.x as `libssl.so.3`, so `ssl`/`hashlib` work (a from-source 2.7.18 build would not,
as upstream 2.7 predates OpenSSL 3.0). The only friction is the `time_t64`
transition, which renamed `libdb5.3` → `libdb5.3t64`; it still provides
`libdb-5.3.so`, so the build installs that lib and `--force-depends` past the
one stale jammy dependency name. `apt-get download` fetches only those seven
packages, so nothing else bleeds in from jammy. This is a stopgap for legacy
Python 2 scripts, not a maintained interpreter.

The 2.7 headers (`python2.7-dev`) are installed too, so `pip2` can build C
extensions — `psycopg2` against `libpq-dev` is the case this was added for. They
live in the same build step as the runtime on purpose: the `-dev` packages carry
strict `= <version>` dependencies on `libpython2.7-stdlib`, so splitting them
across layers risks a version skew.

`uv` (pinned to the host's 0.7.19) and `uvx` are also installed. uv's managed
Pythons (`~/.local/share/uv`) are shared into the box, and uv's package cache
is relocated to `~/git/.cache/uv` (set via `UV_CACHE_DIR` in the image and
`~/.config/uv/uv.toml` on the host). Since your `~/git` is at a different
absolute path on each machine, the launcher passes it to the build as
`--build-arg HOST_GIT_DIR="$GIT_DIR"`; a bare `podman build .` falls back to the
Linux box's path. Because that puts the cache on the same
`~/git` bind-mount as project `.venv`s, uv can **hardlink** wheels into venvs
(fast) both inside and outside the box, instead of falling back to copying.
Venvs on the system
`/usr/bin/python3.14` are fully portable between host and box; a venv pinned to
a **uv-managed** interpreter hardcodes a home-relative path, so since the
container's home differs (`/home/ubuntu`) it may need a `uv sync` to repair
inside the box. Normal `uv run` / `uv sync` / `uv add` handle this automatically.

## PHP

**PHP 8.5** (`cli` + `fpm`) is installed via Ubuntu 26.04's own repos, landing
at `/usr/bin/php` — the same path as the host's `php` (8.5.x) — so php scripts
run unchanged inside the box, the same logic as `python3.14`. The bundled
extensions mirror what the host projects use (`pgsql`, `sqlite3`, `gd`, `zip`)
along with `composer` for dependency management. If a project needs an extension
that isn't bundled, add the matching `php8.5-*` package to the `Containerfile`
and `claude-box --rebuild`.

## Java

**OpenJDK 25** and **Ant 1.10** are installed from Ubuntu 26.04's own repos, so
`java`/`javac` are at `/usr/bin` and the JDK at
`/usr/lib/jvm/java-25-openjdk-amd64`. Sharing the host's `/usr/lib/jvm` by
bind-mount would have been the other option, but that breaks the isolation model,
so it's installed instead.

This is a full **build** environment, not just a runtime: `openjdk-25-jdk-headless`
supplies `javac`/`jar` and the full `openjdk-25-jre` adds the AWT/Swing native
libraries that the Swing apps under `dictionary/validator` (mailpad, jedit) link
against.

Every Java project here builds with a `build.xml` rather than maven or gradle, so
`ant` is installed and neither of those is. The builds use only core Ant tasks
plus a local `macrodef`, so `ant-contrib` and `ant-optional` — present on the host
but unused by them — are deliberately left out; add them to the `Containerfile`
and `claude-box --rebuild` if a build ever needs them.

## Rust

A **rustup-managed stable toolchain** (pinned to the host's — currently 1.93.0)
is installed for the Rust projects under `~/git` (`lucky-commit`, PyNMRSTAR's
pyo3 parser). `rustc`, `cargo`, `clippy` and `rustfmt` are on `PATH`; the `cc`
linker comes from `build-essential` and `pkg-config` is installed for `-sys`
crates that probe for native libs. When the host's `rustup update` moves stable,
bump `RUST_VERSION` in the `Containerfile` and `claude-box --rebuild`, so box and
host don't drift apart silently.

`RUSTUP_HOME`/`CARGO_HOME` point at the **host's** paths
(`~/.rustup`, `~/.cargo`) rather than the container home. Only `~/git` is
bind-mounted out of that home, so those stay the image's own directories — this
is the same host-path mirroring as `python3.14`/`php`, and here it buys
warm builds: cargo's fingerprints hash the absolute paths of `rustc` and of the
crate sources under `~/.cargo/registry`, so with the paths (and the pinned rustc)
matching, a `target/` dir built on the host comes up `Fresh` in the box and vice
versa, instead of triggering a full rebuild on every switch. Since `$HOME` is at
a different absolute path on each machine, the launcher passes it to the build
as `--build-arg HOST_HOME="$HOME"` (the same mechanism as `HOST_GIT_DIR` for
the uv cache); a bare `podman build .` falls back to the Linux box's path.

The launcher mounts the *cache* parts of the host's `~/.cargo` — `registry/`,
`git/` and the `.package-cache*` lock files — into that same path, so the box
reuses crates you've already downloaded instead of re-fetching crates.io on
every run (the container filesystem is `--rm`). `~/.cargo/bin` is deliberately
**not** mounted: it must stay the image's own rustup shims, and a `cargo login`
token lives at the top level of `~/.cargo` too. Sharing the lock files means a
host `cargo` and a box `cargo` can't mutate the cache simultaneously.

`rustup` itself works in the box, but `~/.rustup` is inside the image, so an
added component or target is gone at exit — put anything permanent in the
`Containerfile`. That is also why `RUST_VERSION` wants to track the host: once
the two rustcs differ, the shared `target/` dirs stop being `Fresh` for each
other and every switch pays a rebuild.

## Home-level config

Some of the `dictionary/validator` Java tools read their configuration from
`$HOME` instead of from the repo, so `~/mailpad.properties` and
`~/validator.properties` are mounted into the container home. On the host both
are symlinks into `~/git/dictionary/validator`; Podman resolves them at mount
time, so the box sees the very same file it already sees through the `~/git`
mount — which is why they're mounted read-write rather than read-only. If either
is missing on the host, the launcher just skips it.

## PostgreSQL (ephemeral test databases)

**PostgreSQL 18** (server + client) is installed for tests that need a real
Postgres. It is **not** a persistent service — the `pg-tmp` helper spins up a
throwaway cluster in a `mktemp` data dir with `trust` auth, listening only on a
unix socket in `/tmp`, and everything vanishes when the container exits. It runs
as `ubuntu` (postgres refuses to run as root anyway; there is no `sudo` here).

```sh
eval "$(pg-tmp)"               # inits + starts a cluster, exports PGHOST etc.
createdb testdb
psql -c 'select version();'
```

`pg-tmp` prints the `export`s to stdout and all progress to stderr, so it's safe
to `eval`. For pg-specific behaviour this is the way; if a suite can run on
SQLite instead, `php8.5-sqlite3` is already installed and needs no setup.

## Build toolchain

`build-essential` (gcc/g++/make/libc headers), `libpq-dev`, and `python3.14-dev`
are installed so packages without a usable wheel can be compiled in place — most
often `psycopg2`, which needs `pg_config` and the libpq headers from `libpq-dev`
plus `Python.h` from `python3.14-dev` (or `python2.7-dev` for the py2 build).
`libpq-dev` is interpreter-agnostic and serves both. Since there is no `sudo` in the box,
anything else a source build needs has to be added to the `Containerfile`
followed by a `claude-box --rebuild`.

## Browser tests (Chrome) — amd64 only

Google Chrome (matching the host version) is installed for browser-based tests
such as nmrhub's Angular/Karma unit tests. `CHROME_BIN` points at a shim
(`chrome-headless`) that adds the flags a containerized Chrome needs
(`--no-sandbox --headless=new --disable-gpu --disable-dev-shm-usage`), so a
`karma.conf.js` that says `browsers: ['Chrome']` runs unchanged. For a one-shot
run use Angular's non-watch flag, e.g. from `frontend/`:

```sh
npm test -- --watch=false      # or: ng test --watch=false
```

On an arm64 host Chrome is absent (see the arch table above) and the shim exits
127 with a note. Run browser tests on the host or on the Linux box; if they're
ever needed in an arm64 box, Playwright's chromium does have Linux arm64 builds
(`npx playwright install --with-deps chromium`) and could back the shim.

## Files

- `Containerfile` — image definition (Ubuntu 26.04 + Python 3.14 / 2.7 + Node 24 + PHP 8.5 + OpenJDK 25 / Ant + Rust 1.93 + PostgreSQL 18 + git / CVS + Claude Code).
- `box-entry` — container entrypoint (runs `claude` by default; `bash`/`shell` for a shell).
- `box-CLAUDE.md` — what Claude is told about the sandbox (toolchain, no `sudo`, `pg-tmp`, …). Baked in as `/etc/claude-code/CLAUDE.md`, Claude Code's machine-wide memory file, so sessions in the box load it and plain `claude` on the host doesn't.
- `pg-tmp` — spins up a throwaway PostgreSQL for tests (`eval "$(pg-tmp)"`).
- `claude-box` — host launcher (symlinked into `~/.local/bin`).
- `claude-acct` — account-choosing wrapper for plain, unsandboxed `claude` (symlinked into `~/.local/bin`, reached via `alias claude=claude-acct`).
- `claude-account` — account selection shared by both launchers (sourced, not run).

## Notes

- **No `git push`**: SSH keys/tokens are intentionally not mounted, so Claude
  can commit but can't push. To allow pushing, mount a narrowly-scoped token
  rather than your SSH key.
- Your Claude login persists across runs because the account's config
  (`~/.claude` + `~/.claude.json`, or the work config dirs) is mounted read-write.
- Because `~/.claude` is mounted, anything your host settings point at runs
  inside the box too — including a custom `statusLine` command. Those hooks
  execute against the *image's* PATH, not the host's, so the interpreters they
  use have to exist here: `jq` is installed for exactly this reason (the
  status-line script parses Claude's JSON with it). A helper that shells out to
  something the image lacks fails silently and the status line just degrades.
- **Time zone**: the image itself is UTC, but the launcher passes the host's
  zone name in as `TZ` (from the host's `$TZ`, else the `/etc/localtime`
  symlink), so times Claude prints — usage-limit resets and the like — match
  plain `claude`. It is a name rather than `podman run --tz=local` because on
  macOS `local` would mean the podman VM's zone, not the Mac's. The zone files
  come from the image's `tzdata`, which python3.14 already depends on.
- The image sets `CLAUDE_BOX=1` as a cheap marker so Claude can tell it's in the
  sandbox (test `$CLAUDE_BOX`, no process spawned). What that implies (`pg-tmp` and
  the pre-baked toolchain are available, `apt-get` isn't) is spelled out in
  `box-CLAUDE.md`, not in the global `~/.claude/CLAUDE.md`.
- The host `docker` group (daemon-based, root-equivalent) is unrelated to this
  setup and unused; everything here goes through rootless Podman.
