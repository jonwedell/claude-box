# claude-box

This directory defines `claude-box`: a rootless-Podman sandbox for running
Claude Code unattended. Before editing anything here, **read `README.md`** — it
explains the isolation model and the rationale behind each piece of the image
(why Ubuntu 26.04, the Python/venv path matching, uv cache layout, Chrome
shim, PHP, etc.). That saves you from scanning every file to rebuild context.

## Files

- `Containerfile` — image definition. Mirror host tools at their host paths
  (e.g. `python3.14` at `/usr/bin/python3.14`, `php` at `/usr/bin/php`) rather
  than bind-mounting host binaries, which would break isolation.
- `box-entry` — container entrypoint.
- `box-CLAUDE.md` — instructions for Claude sessions inside the box, installed as
  `/etc/claude-code/CLAUDE.md`. Update it when a toolchain version changes.
- `claude-box` — host launcher (symlinked into `~/.local/bin`).
- `claude-acct` — account-choosing wrapper for plain `claude` on the host
  (symlinked into `~/.local/bin`, used via `alias claude=claude-acct`).
- `claude-account` — work/personal account selection, sourced by both launchers.

After changing the `Containerfile`, rebuild with `claude-box --rebuild` and keep
`README.md` in sync with the change.
