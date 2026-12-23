# claude-box: a rootless-Podman sandbox for running Claude Code unattended.
#
# Base is Ubuntu 26.04, matching the host, specifically so that python3.14 lives at
# /usr/bin/python3.14 — the same path your host used to create its venvs.
# That makes `source venv/bin/activate` work unchanged inside the box
# (the venv's bin/python symlink and pyvenv.cfg base-executable both point
# at /usr/bin/python3.14).
#
# The host UID (1000) maps to Ubuntu's built-in `ubuntu` user (also UID 1000)
# via `--userns=keep-id`, so files Claude writes under ~/git are owned by you
# on the host and your IDE edits them with no ownership friction.
FROM ubuntu:26.04

ENV DEBIAN_FRONTEND=noninteractive

# python3.14 + venv/pip   - matches host interpreter path for venv compatibility
# git / cvs               - repo operations
# ripgrep                 - Claude's search tooling
# less / procps           - pager + process tools Claude shells out to
# jq                      - needed by ~/.claude/statusline.sh (mounted from the
#                           host), which parses Claude's status-line JSON with it
# ca-certificates/curl/gnupg - TLS + NodeSource setup
# nodejs (24.x, NodeSource) - runtime for Claude Code
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl gnupg \
        python3.14 python3.14-venv python3-pip \
        git cvs ripgrep less procps jq \
    && curl -fsSL https://deb.nodesource.com/setup_24.x | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && rm -rf /var/lib/apt/lists/*

# uv (Astral), pinned to match the host version, for uv-managed projects.
# Copied as a static binary from the official image — no pip / PEP-668 hassle.
COPY --from=ghcr.io/astral-sh/uv:0.7.19 /uv /uvx /usr/local/bin/

# Google Chrome (matches the host) for browser-based tests — e.g. nmrhub's
# Angular/Karma unit tests via `ng test`. Installing the .deb from Google's apt
# repo pulls in all the runtime libs Chrome needs; fonts-liberation covers
# rendering. The chrome-headless shim (CHROME_BIN below) adds the flags a
# containerized Chrome requires, so karma.conf's `browsers: ['Chrome']` works.
#
# amd64 only: Google publishes no Linux arm64 Chrome build, and Ubuntu's
# `chromium-browser` is just a snap-transitional stub (snapd can't run here), so
# on an Apple-Silicon host the whole layer is skipped rather than failing the
# build. Everything else in the image is arch-independent; the shim prints a
# clear error if something tries to launch Chrome there. See README.
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    if [ "$arch" != "amd64" ]; then \
        echo "claude-box: skipping Google Chrome — no Linux $arch build is published"; \
    else \
        curl -fsSL https://dl.google.com/linux/linux_signing_key.pub \
            | gpg --dearmor -o /usr/share/keyrings/google-chrome.gpg; \
        echo "deb [arch=amd64 signed-by=/usr/share/keyrings/google-chrome.gpg] http://dl.google.com/linux/chrome/deb/ stable main" \
            > /etc/apt/sources.list.d/google-chrome.list; \
        apt-get update; \
        apt-get install -y --no-install-recommends google-chrome-stable fonts-liberation; \
        rm -rf /var/lib/apt/lists/*; \
    fi
COPY chrome-headless /usr/local/bin/chrome-headless
RUN chmod +x /usr/local/bin/chrome-headless

# PHP 8.5 — matches the host's /usr/bin/php (PHP 8.5.x). Ubuntu 26.04 ships
# PHP 8.5 in its own repos at the same /usr/bin/php path, so php scripts and
# tooling run unchanged inside the box, the same way python3.14 does.
# php8.5-cli pulls the interpreter and php8.5-fpm the FastCGI runtime; the
# extension set mirrors what the host projects actually use (pgsql/sqlite3 for
# DB access, gd for images, zip for archives). composer handles dependencies.
RUN apt-get update && apt-get install -y --no-install-recommends \
        php8.5-cli php8.5-common php8.5-fpm \
        php8.5-pgsql php8.5-sqlite3 php8.5-gd php8.5-zip \
        composer \
    && rm -rf /var/lib/apt/lists/*

# PostgreSQL 18 server for ephemeral test databases. Not a persistent service:
# the `pg-tmp` helper inits a throwaway cluster in a mktemp dir with `trust`
# auth, listening only on a unix socket in /tmp, and it vanishes with the
# container. Ubuntu 26.04 ships PostgreSQL 18; its server binaries live under
# /usr/lib/postgresql/18/bin (not on PATH), which pg-tmp calls directly. Runs
# as `ubuntu` — postgres refuses to run as root anyway, and initdb/pg_ctl are
# happy as an ordinary user against a data dir it owns. php8.5-pgsql (above)
# and postgresql-client cover the client side.
RUN apt-get update && apt-get install -y --no-install-recommends \
        postgresql postgresql-client \
    && rm -rf /var/lib/apt/lists/*
COPY pg-tmp /usr/local/bin/pg-tmp
RUN chmod +x /usr/local/bin/pg-tmp

# C toolchain + headers for building native extensions from source — pip/uv fall
# back to compiling when a project pins a version with no manylinux wheel (e.g.
# psycopg2, which needs libpq-dev's pg_config and libpq headers, plus Python.h
# from python3.14-dev). libpq-dev is interpreter-agnostic, so it also covers
# python2 builds; the py2 headers come from jammy in the layer below. Kept as its
# own layer, after the language runtimes, so adding to it doesn't invalidate them.
RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential libpq-dev python3.14-dev \
    && rm -rf /var/lib/apt/lists/*

# Python 2.7 — Ubuntu dropped python2 from its repos after jammy, so pull jammy's .debs
# (python2.7 2.7.18-13ubuntu1.5). Jammy and resolute (26.04) both ship openssl 3.x
# as libssl.so.3 and jammy's build is patched for it, so ssl/hashlib work (a from-source 2.7.18
# would not, since upstream 2.7 predates openssl 3.0). The time_t64 transition
# renamed libdb5.3 -> libdb5.3t64 (among others); that still provides
# libdb-5.3.so, so we install it first and --force-depends past the one jammy
# Depends line that still names the pre-t64 package. `apt-get download` (not a
# full jammy pin) resolves the current jammy version and grabs *only* these seven
# packages, so nothing else leaks in from jammy. python2 -> python2.7 and pip2
# (last py2 pip via get-pip) are added so legacy scripts run unchanged.
#
# The -dev packages (libpython2.7, libpython2.7-dev, python2.7-dev) are here
# rather than in the build-toolchain layer above because they carry strict
# `= <version>` depends on libpython2.7-stdlib: they have to be downloaded and
# unpacked in the same step as the runtime or the versions can skew. jammy-security
# is listed alongside jammy so every one of them resolves to the patched
# 2.7.18-13ubuntu1.5 (plain `jammy` alone still offers 13ubuntu1). libexpat1-dev
# is resolute's and satisfies the one build-dep the py2 headers name.
#
# Mirror depends on the arch: archive/security.ubuntu.com carry only amd64/i386,
# every other port (arm64 on Apple Silicon) lives on ports.ubuntu.com. Jammy
# built all seven of these for arm64 too, so py2 works on both.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        libdb5.3t64 libncursesw6 libtinfo6 \
        libbz2-1.0 libffi8 libexpat1 libexpat1-dev libnsl2 libtirpc3 \
        libreadline8 libsqlite3-0 libssl3 libcrypt1 media-types; \
    if [ "$(dpkg --print-architecture)" = "amd64" ]; then \
        { echo 'deb http://archive.ubuntu.com/ubuntu jammy main universe'; \
          echo 'deb http://security.ubuntu.com/ubuntu jammy-security main universe'; \
        } > /etc/apt/sources.list.d/jammy-py2.list; \
    else \
        { echo 'deb http://ports.ubuntu.com/ubuntu-ports jammy main universe'; \
          echo 'deb http://ports.ubuntu.com/ubuntu-ports jammy-security main universe'; \
        } > /etc/apt/sources.list.d/jammy-py2.list; \
    fi; \
    apt-get update; \
    ( cd /tmp && apt-get download \
        libpython2.7-minimal python2.7-minimal libpython2.7-stdlib python2.7 \
        libpython2.7 libpython2.7-dev python2.7-dev ); \
    rm /etc/apt/sources.list.d/jammy-py2.list; \
    dpkg -i --force-depends \
        /tmp/libpython2.7-minimal_*.deb /tmp/python2.7-minimal_*.deb \
        /tmp/libpython2.7-stdlib_*.deb /tmp/python2.7_*.deb \
        /tmp/libpython2.7_*.deb /tmp/libpython2.7-dev_*.deb \
        /tmp/python2.7-dev_*.deb; \
    ln -sf /usr/bin/python2.7 /usr/local/bin/python2; \
    curl -fsSL https://bootstrap.pypa.io/pip/2.7/get-pip.py -o /tmp/get-pip.py; \
    python2 /tmp/get-pip.py; \
    rm -f /tmp/*.deb /tmp/get-pip.py; \
    rm -rf /var/lib/apt/lists/*

# OpenJDK 25 + Ant, from Ubuntu's own repos, so java/javac land at /usr/bin and the
# JDK at /usr/lib/jvm/java-25-openjdk-amd64. Bind-mounting the host's /usr/lib/jvm
# would break the isolation model, so it's installed rather than shared.
# -jdk-headless carries javac/jar (so this is a build environment, not just a
# runtime) and the full -jre adds the AWT/Swing native libs the Swing apps under
# dictionary/validator (mailpad, jedit) link against.
# ant because every Java project here builds with build.xml, not maven/gradle; their
# builds use only core tasks plus a local macrodef, so ant-contrib/ant-optional
# (present on the host but unused) are deliberately left out.
RUN apt-get update && apt-get install -y --no-install-recommends \
        openjdk-25-jdk-headless openjdk-25-jre ant \
    && rm -rf /var/lib/apt/lists/*

# Rust — rustup-managed toolchain, pinned to the host's current stable. Bump
# RUST_VERSION and `claude-box --rebuild` when the host's rustup moves; a concrete
# version here means the box and host agree on rustc rather than drifting apart
# silently, the same reasoning as the pinned uv.
# RUSTUP_HOME/CARGO_HOME deliberately use the *host's* paths (~jon/.cargo,
# ~jon/.rustup) instead of the container home: only ~/git is bind-mounted out of
# that home, so these stay the image's own directories, and matching the paths
# means the crate sources cargo records in build artifacts (and the registry cache
# the launcher mounts in) line up with the host's — the same host-path-mirroring
# logic as python3.14/php. Everything cargo needs to write at runtime lives
# under those two dirs, hence the chown to `ubuntu`.
# --profile minimal plus clippy/rustfmt mirrors what the host actually uses to
# build; it drops rust-docs (~150MB of HTML nothing in here reads), the same way
# ant-contrib is left out of the Java layer. pkg-config comes along because most
# -sys crates shell out to it to find native libs; the libs themselves have to be
# added here when a crate needs one, since there is no sudo in the box.
# HOST_HOME is the host's $HOME, which differs per machine (/zdrive/work/home/jon
# on the Linux box, /Users/jon on a Mac); the launcher passes it in with
# --build-arg HOST_HOME="$HOME", same as HOST_GIT_DIR below. The default keeps a
# bare `podman build .` working on the Linux box.
ARG HOST_HOME=/zdrive/work/home/jon
ARG RUST_VERSION=1.93.0
ENV RUSTUP_HOME=${HOST_HOME}/.rustup \
    CARGO_HOME=${HOST_HOME}/.cargo
RUN apt-get update && apt-get install -y --no-install-recommends pkg-config \
    && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL https://sh.rustup.rs -o /tmp/rustup-init.sh \
    && sh /tmp/rustup-init.sh -y --no-modify-path --profile minimal \
        --default-toolchain "${RUST_VERSION}" -c clippy -c rustfmt \
    && rm /tmp/rustup-init.sh \
    && chown -R ubuntu:ubuntu "$RUSTUP_HOME" "$CARGO_HOME"

# Claude Code itself. The version comes from a build ARG (default `latest`), so a
# plain `podman build` installs the newest release. `claude-box --rebuild`
# resolves npm's current version and passes it as --build-arg CLAUDE_VERSION=...;
# a concrete value there busts this layer's cache whenever a new release exists,
# so --rebuild reliably updates. A bare `@latest` RUN line would instead stay
# cached forever (--rebuild is a plain `podman build`, not --no-cache) and never
# move. The launcher separately checks npm on startup and nudges toward
# --rebuild when the running box is behind.
# Also expose claude at $HOME/.local/bin/claude — the location Claude's
# install-health check expects — and disable the auto-updater, which would
# otherwise warn and try to "repair"/update a global install it can't write to
# from inside the container.
# Pre-create ~/.local/{bin,share/applications} owned by `ubuntu` so they stay
# writable after the ~/.local/share/uv bind-mount (which otherwise leaves the
# parent root-owned) — Chrome's first-run writes to share/applications.
# CLAUDE_VERSION pins the Claude Code release to install. The launcher resolves
# the current version with `npm view` on the host and passes it in, so the value
# only changes when a new release exists and only this layer is invalidated. A
# bare `podman build` defaults to @latest.
#
# CLAUDE_CODE_REFRESH exists purely to bust this layer's cache when the launcher
# can't resolve a version (no npm on the host, or offline): `claude-box
# --rebuild` then passes a timestamp instead, so a rebuild still picks up the
# latest published version rather than reusing the npm layer from the first
# build (which left the box pinned to an old `claude` that then nagged about
# upgrading).
ARG CLAUDE_VERSION=latest
ARG CLAUDE_CODE_REFRESH=0
RUN echo "claude-code refresh: ${CLAUDE_CODE_REFRESH}" \
    && npm install -g @anthropic-ai/claude-code@${CLAUDE_VERSION} && npm cache clean --force \
    && mkdir -p /home/ubuntu/.local/bin /home/ubuntu/.local/share/applications \
    && ln -sf "$(command -v claude)" /home/ubuntu/.local/bin/claude \
    && chown -R ubuntu:ubuntu /home/ubuntu/.local
# Keep uv's cache under ~/git (the same absolute path on host and in the box).
# Because ~/git is a single bind-mount, the cache and any project's .venv share
# one filesystem, so uv can hardlink wheels into venvs (fast) instead of copying.
# That path is the *host's* ~/git, which differs per machine (/zdrive/work/home/
# jon/git on the Linux box, /Users/jon/git on a Mac), so the launcher passes it
# in with --build-arg HOST_GIT_DIR="$GIT_DIR"; the default just keeps a bare
# `podman build .` working.
# CLAUDE_BOX marks the environment as this sandbox, so Claude can cheaply tell
# it's running in the box (test for $CLAUDE_BOX) without shelling out — e.g. to
# decide whether pg-tmp / the pre-baked toolchain are available.
ARG HOST_GIT_DIR=/zdrive/work/home/jon/git
ENV DISABLE_AUTOUPDATER=1 \
    CLAUDE_BOX=1 \
    UV_CACHE_DIR=${HOST_GIT_DIR}/.cache/uv \
    CHROME_BIN=/usr/local/bin/chrome-headless \
    PATH="/home/ubuntu/.local/bin:${CARGO_HOME}/bin:${PATH}"

# Instructions for Claude about the sandbox itself (toolchain, no sudo, pg-tmp...).
# /etc/claude-code/CLAUDE.md is Claude Code's machine-wide memory file, so every
# session in the box loads it, whichever account is mounted, while plain `claude`
# on the host never sees it. Keep its versions in step with the layers above.
COPY --chmod=644 box-CLAUDE.md /etc/claude-code/CLAUDE.md

COPY box-entry /usr/local/bin/box-entry
RUN chmod +x /usr/local/bin/box-entry

# Ubuntu 26.04 ships a non-root `ubuntu` user at UID 1000. Never run as root.
USER ubuntu
WORKDIR /home/ubuntu
ENTRYPOINT ["/usr/local/bin/box-entry"]
