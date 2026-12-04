#!/bin/sh
# Keeps a managed reverse-proxy block at the end of Home Assistant's configuration.yaml.
# Usage: TRUSTED_PROXIES="10.42.0.0/16 ..." ensure-proxy-config.sh CONFIG_FILE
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

# Step 1: the file without the managed block (verifies BEGIN comes before END).
awk -v b="$BEGIN_MARK" -v e="$END_MARK" '
  index($0, b) == 1 { if (inblk) bad = 1; inblk = 1; next }
  index($0, e) == 1 { if (!inblk) bad = 1; inblk = 0; next }
  !inblk { print }
  END { if (inblk || bad) exit 3 }
' "$cfg" > "$stripped" || {
  log "END marker before BEGIN (or BEGIN without END) in $cfg; leaving it unchanged, fix it by hand"
  exit 0
}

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
sep=
if [ -s "$new" ] && [ "$nb" -eq 0 ]; then sep=yes; fi
{
  if [ -n "$sep" ]; then echo; fi
  echo "$BEGIN_LINE"
  echo "http:"
  echo "  use_x_forwarded_for: true"
  echo "  trusted_proxies:"
  set -f
  for p in $TRUSTED_PROXIES; do echo "    - $p"; done
  set +f
  echo "$END_MARK"
} >> "$new"

if [ ! -s "$new" ]; then
  log "internal error: empty result; leaving $cfg unchanged"
  exit 0
fi
if cmp -s "$cfg" "$new"; then
  log "$cfg already current"
  exit 0
fi

# Keep owner and mode of the original, then swap it in atomically.
cp -p "$cfg" "$stripped"
cat "$new" > "$stripped"
mv "$stripped" "$cfg"
log "updated the managed proxy block in $cfg"
