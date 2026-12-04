#!/bin/sh
# Keeps a managed reverse-proxy block at the end of Home Assistant's configuration.yaml.
# Usage: TRUSTED_PROXIES="10.42.0.0/16 ..." ensure-proxy-config.sh CONFIG_FILE
# (AWK=<path> overrides the awk binary; the tests use it to inject a failing one.)
#
# POSIX sh + BusyBox awk (runs as an init container in the HA image). Each step writes its
# own temp file (no pipes, so `set -e` sees every failure); the file is replaced with `mv`
# from the same directory, only with a complete non-empty result, and only when it changes.
# Anything odd (own http: key, unpaired/repeated markers) leaves the file alone and exits 0.
set -eu

BEGIN_MARK='# BEGIN rv-home-assistant chart'
END_MARK='# END rv-home-assistant chart'
BEGIN_LINE='# BEGIN rv-home-assistant chart: reverse proxy (managed; edit trustedProxies in the chart)'

log() { echo "ensure-proxy-config: $*"; }

cfg="${1:?usage: ensure-proxy-config.sh CONFIG_FILE}"

if [ ! -f "$cfg" ]; then
  log "$cfg does not exist yet (Home Assistant creates it on first start); nothing to do"
  exit 0
fi
if [ -z "$(echo "${TRUSTED_PROXIES:-}" | tr -d ' \t')" ]; then
  log "TRUSTED_PROXIES is empty; leaving $cfg unchanged"
  exit 0
fi

dir="$(dirname "$cfg")"
base="$(basename "$cfg")"
stripped="$(mktemp "$dir/.$base.stripped.XXXXXX")"
new="$(mktemp "$dir/.$base.new.XXXXXX")"
trap 'rm -f "$stripped" "$new"' EXIT

nb="$(grep -c "^$BEGIN_MARK" "$cfg" || true)"
ne="$(grep -c "^$END_MARK" "$cfg" || true)"
if [ "$nb" -gt 1 ] || [ "$ne" -gt 1 ]; then
  log "more than one managed BEGIN/END marker in $cfg (BEGIN: $nb, END: $ne); leaving it unchanged, fix it by hand"
  exit 0
fi
if [ "$nb" -ne "$ne" ]; then
  log "unpaired marker in $cfg (BEGIN: $nb, END: $ne); leaving it unchanged, fix it by hand"
  exit 0
fi

# BusyBox awk exits 0 even when it could not write its output (disk full), so nothing built
# from $stripped is trusted until its size is checked by other means (line counts from grep).
lines() { grep -c '' "$1" || true; }
total="$(lines "$cfg")"
blocklines=0
if [ "$nb" -eq 1 ]; then
  bl="$(grep -n "^$BEGIN_MARK" "$cfg")"
  el="$(grep -n "^$END_MARK" "$cfg")"
  bl="${bl%%:*}"
  el="${el%%:*}"
  if [ "$el" -lt "$bl" ]; then
    log "END marker before BEGIN marker in $cfg; leaving it unchanged, fix it by hand"
    exit 0
  fi
  blocklines=$((el - bl + 1))
fi
unsafe() { log "could not process $cfg safely (I/O error?); left unchanged"; exit 0; }

# Step 1: the file without the managed block.
rc=0
# shellcheck disable=SC2016  # awk program, not shell
"${AWK:-awk}" -v b="$BEGIN_MARK" -v e="$END_MARK" '
  index($0, b) == 1 { inblk = 1; next }
  index($0, e) == 1 { inblk = 0; next }
  !inblk { print }
' "$cfg" > "$stripped" || rc=$?
[ "$rc" -eq 0 ] || unsafe
[ "$(lines "$stripped")" -eq $((total - blocklines)) ] || unsafe

# Step 2: a user's own top-level http: key makes ours a duplicate.
if grep -q '^http:' "$stripped"; then
  log "$cfg has its own top-level http: key outside the managed block; leaving it unchanged (add use_x_forwarded_for and trusted_proxies there yourself)"
  exit 0
fi

# Step 3: stripped file + the managed block.
cp "$stripped" "$new"
if [ -s "$new" ] && [ -n "$(tail -c 1 "$new")" ]; then
  echo >> "$new"
fi
set -f
# shellcheck disable=SC2086  # word splitting of the CIDR list is intended
set -- $TRUSTED_PROXIES
set +f
np=$#
sep=
if [ -s "$new" ] && [ "$nb" -eq 0 ]; then sep=yes; fi
{
  if [ -n "$sep" ]; then echo; fi
  echo "$BEGIN_LINE"
  echo "http:"
  echo "  use_x_forwarded_for: true"
  echo "  trusted_proxies:"
  for p in "$@"; do echo "    - $p"; done
  echo "$END_MARK"
} >> "$new"

extra=0
if [ -n "$sep" ]; then extra=1; fi
[ "$(lines "$new")" -eq $(( $(lines "$stripped") + extra + 5 + np )) ] || unsafe
if cmp -s "$cfg" "$new"; then
  log "$cfg already current"
  exit 0
fi

# Keep owner and mode of the original, then swap it in atomically.
cp -p "$cfg" "$stripped"
cat "$new" > "$stripped" || unsafe
cmp -s "$new" "$stripped" || unsafe
mv "$stripped" "$cfg"
log "updated the managed proxy block in $cfg"
