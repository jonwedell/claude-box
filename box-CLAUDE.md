# claude-box sandbox

You're running inside the claude-box Podman sandbox (defined in `~/git/claude`;
`$CLAUDE_BOX` is set here and nowhere else). In the box:

- **Toolchain is pre-baked at host paths**: `python3.14` (+ venv/pip), `python2`
  (legacy), `uv`/`uvx`, Node 24, PHP 8.5 (`pgsql`/`sqlite3`/`gd`/`zip` +
  composer), OpenJDK 25 (JDK, so `javac` too) with `ant`, Rust stable
  (`cargo`/`rustc`/`clippy`/`rustfmt` via rustup, crate cache shared with the
  host), Google Chrome for headless browser tests (`$CHROME_BIN`), git, ripgrep.
  Assume the tools a project needs are already here.
- **The system Python moved from 3.12 to 3.14** in December 2026, along with the
  host's upgrade to Ubuntu 26.04; `python3.12` is no longer installed. I deleted
  the old 3.12 venvs, so a project may have no venv until one is recreated with
  `python3.14`. If a project's pinned dependencies won't install on 3.14
  (typically no wheel for it, or a source build that fails), the pins probably
  predate the upgrade: update those package versions in the project rather than
  going back to an older Python, and tell me which ones you changed. Use the
  standard `.venv` or `venv` location, not a second venv such as `.venv-host`.
- **You cannot install system packages**: there is no `sudo` and you are a
  non-root user. Don't attempt `apt-get`/`apt` — it will fail. If something is
  genuinely missing, tell me so I can add it to the `Containerfile` and rebuild,
  rather than working around it.
- **Ephemeral PostgreSQL for tests**: `eval "$(pg-tmp)"` starts a throwaway
  cluster and exports `PGHOST`/`PGPORT`/`PGUSER`/`PGDATABASE`. It does not
  persist across runs. Only spin it up when a task actually needs Postgres —
  don't run `pg-tmp` just to check availability.
- **No `git push`**: credentials aren't mounted, so commit freely but don't
  expect push to work.
- **`/projects/BMRB` is an SSH mount**: never run broad `find`, `rg`, `grep -r`,
  `du`, or globs over thousands of files there; it locks the mount up. Read
  specific known paths only. If a task needs a search across many entries, ask
  me to run it on the server instead.
