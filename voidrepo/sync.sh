#!/bin/sh

set -e

PIDFILE=/tmp/sync.pid

if [ -f "$PIDFILE" ] && kill -0 "$(cat $PIDFILE)" 2>/dev/null; then
  echo "level=warn msg=\"sync already running, skipping\" pid=$(cat $PIDFILE)"
  exit 0
fi

echo $$ >"$PIDFILE"
trap 'rm -f "$PIDFILE"' EXIT

rsync \
  --recursive \
  --links \
  --hard-links \
  --safe-links \
  --perms \
  --times \
  --fuzzy \
  --delete-delay \
  --delay-updates \
  --timeout=3600 \
  --contimeout=120 \
  --partial \
  --partial-dir=.partial \
  --no-motd \
  --out-format='level=info time="%t" op=%o file="%f" size=%l' \
  --include="current/" \
  --include="current/*.x86_64.*" \
  --include="current/x86_64-repodata" \
  --include="current/bootstrap/" \
  --include="current/bootstrap/*.x86_64.*" \
  --include="current/bootstrap/x86_64-repodata" \
  --include="current/debug/" \
  --include="current/debug/*.x86_64.*" \
  --include="current/debug/x86_64-repodata" \
  --include="current/nonfree/" \
  --include="current/nonfree/*.x86_64.*" \
  --include="current/nonfree/x86_64-repodata" \
  --include="current/multilib/" \
  --include="current/multilib/*.x86_64.*" \
  --include="current/multilib/x86_64-repodata" \
  --include="current/multilib/bootstrap/" \
  --include="current/multilib/bootstrap/*.x86_64.*" \
  --include="current/multilib/bootstrap/x86_64-repodata" \
  --include="current/multilib/nonfree/" \
  --include="current/multilib/nonfree/*.x86_64.*" \
  --include="current/multilib/nonfree/x86_64-repodata" \
  --include="current/musl/" \
  --include="current/musl/*.x86_64-musl.*" \
  --include="current/musl/x86_64-musl-repodata" \
  --include="current/musl/bootstrap/" \
  --include="current/musl/bootstrap/*.x86_64-musl.*" \
  --include="current/musl/bootstrap/x86_64-musl-repodata" \
  --include="current/musl/nonfree/" \
  --include="current/musl/nonfree/*.x86_64-musl.*" \
  --include="current/musl/nonfree/x86_64-musl-repodata" \
  --include="current/aarch64/" \
  --include="current/aarch64/*.aarch64.*" \
  --include="current/aarch64/*.aarch64-musl.*" \
  --include="current/aarch64/aarch64-repodata" \
  --include="current/aarch64/aarch64-musl-repodata" \
  --include="current/aarch64/bootstrap/" \
  --include="current/aarch64/bootstrap/*.aarch64.*" \
  --include="current/aarch64/bootstrap/*.aarch64-musl.*" \
  --include="current/aarch64/bootstrap/aarch64-repodata" \
  --include="current/aarch64/bootstrap/aarch64-musl-repodata" \
  --include="current/aarch64/nonfree/" \
  --include="current/aarch64/nonfree/*.aarch64.*" \
  --include="current/aarch64/nonfree/*.aarch64-musl.*" \
  --include="current/aarch64/nonfree/aarch64-repodata" \
  --include="current/aarch64/nonfree/aarch64-musl-repodata" \
  --include="man/" \
  --include="man/x86_64/" \
  --include="man/x86_64/**" \
  --include="docs/" \
  --include="docs/**" \
  --include="xlocate/" \
  --include="xlocate/**" \
  --exclude="*" \
  "${RSYNC_ARGS}" \
  "rsync://repo-sync.voidlinux.org/voidlinux" \
  "/data/voidrepo"

echo "level=info time=\"$(date '+%Y/%m/%d %H:%M:%S')\" msg=\"sync finished\""
