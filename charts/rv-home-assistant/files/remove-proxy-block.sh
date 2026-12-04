#!/bin/sh
# remove-proxy-block.sh CONFIG_FILE
#
# Takes the chart's old managed reverse-proxy block back out of Home Assistant's configuration.yaml.
# Home Assistant 2026.x keeps its HTTP settings (reverse proxy, trusted proxies) in .storage/http and edits them in
# the UI (Settings > System > Network). It migrates an http: block from YAML once, then ignores it and shows a repair
# issue ("HTTP YAML configuration is ignored after migration") while the block is there. The block this chart used to
# write is exactly that, so it goes.
#
# Removes only one complete pair: the BEGIN line, everything up to the END line, the END line. Anything else is left
# alone and logged: no block (silent), a BEGIN without an END, an END before the BEGIN, more than one block. Every
# other byte of the file is kept, including line endings and an unterminated last line.
#
# The file is replaced only by a result whose size was checked by a second, independent route (an I/O error that
# writes less but exits 0 cannot get through), with cp -p then mv in the same directory, so mode and owner stay.
# Missing file: nothing to do. Runs as an init container that fails open: Home Assistant starts whatever happens.
#
# REMOVE_PROXY_TAIL is a test seam (default: tail). POSIX sh; BusyBox-compatible.
set -eu

cfg="${1:?usage: remove-proxy-block.sh CONFIG_FILE}"
TAIL="${REMOVE_PROXY_TAIL:-tail}"
BEGIN='# BEGIN rv-home-assistant chart: reverse proxy (managed; edit trustedProxies in the chart)'
END='# END rv-home-assistant chart'

log() { echo "remove-proxy-block: $*"; }

[ -f "$cfg" ] || exit 0

dir="$(dirname "$cfg")"
new="$dir/.remove-proxy-block.new.$$"
head_part="$dir/.remove-proxy-block.head.$$"
upto_end="$dir/.remove-proxy-block.upto.$$"
plain="$dir/.remove-proxy-block.plain.$$"
trap 'rm -f "$new" "$head_part" "$upto_end" "$plain"' EXIT

# Marker lines, matched whole, ignoring a CRLF line ending. Line numbers are the same in the stripped copy.
tr -d '\r' < "$cfg" > "$plain"
nb="$(grep -c -x -F -- "$BEGIN" "$plain" || true)"
ne="$(grep -c -x -F -- "$END" "$plain" || true)"
[ "$nb" -eq 0 ] && [ "$ne" -eq 0 ] && exit 0
if [ "$nb" -ne 1 ] || [ "$ne" -ne 1 ]; then
  log "left $cfg unchanged: found $nb BEGIN and $ne END marker line(s); remove the old reverse-proxy block by hand"
  exit 0
fi
b="$(grep -n -x -F -- "$BEGIN" "$plain" | cut -d: -f1)"
e="$(grep -n -x -F -- "$END" "$plain" | cut -d: -f1)"
if [ "$e" -lt "$b" ]; then
  log "left $cfg unchanged: the END marker comes before the BEGIN marker; remove the old block by hand"
  exit 0
fi

unsafe() { log "could not process $cfg safely (I/O error?); left it unchanged"; exit 0; }

# The result: the lines before BEGIN, then the bytes after END's line.
head -n "$((b - 1))" "$cfg" > "$new" || unsafe
"$TAIL" -n "+$((e + 1))" "$cfg" >> "$new" || unsafe

# Second route to the expected size: the whole file minus the bytes of lines b..e.
head -n "$((b - 1))" "$cfg" > "$head_part" || unsafe
head -n "$e" "$cfg" > "$upto_end" || unsafe
total="$(wc -c < "$cfg")"
block_bytes="$(( $(wc -c < "$upto_end") - $(wc -c < "$head_part") ))"
[ "$(wc -c < "$new")" -eq "$((total - block_bytes))" ] || unsafe
# and it must start with exactly the original's lines before BEGIN
head -c "$(wc -c < "$head_part")" "$new" > "$plain" || unsafe
cmp -s "$plain" "$head_part" || unsafe

cp -p "$cfg" "$upto_end" || unsafe     # a file with the original's mode and owner
cat "$new" > "$upto_end" || unsafe
cmp -s "$upto_end" "$new" || unsafe
mv "$upto_end" "$cfg" || unsafe
log "removed the old reverse-proxy block from $cfg (Home Assistant keeps these settings in Settings > System > Network)"
