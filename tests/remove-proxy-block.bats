#!/usr/bin/env bats
# remove-proxy-block.sh: takes the chart's old managed reverse-proxy block back out of HA's configuration.yaml.
# Home Assistant 2026.x keeps its HTTP settings in .storage/http (Settings > System > Network) and ignores an
# http: block in YAML once it has migrated, raising a repair issue while the block is there.
# Always run through `sh` so a BusyBox sh first on PATH is what gets tested.
# Run from the repo root:  bats tests

bats_require_minimum_version 1.5.0

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  S="$REPO/charts/rv-home-assistant/files/remove-proxy-block.sh"
  CFGDIR="$BATS_TEST_TMPDIR/cfg"
  mkdir -p "$CFGDIR"
  CFG="$CFGDIR/configuration.yaml"
  BEGIN='# BEGIN rv-home-assistant chart: reverse proxy (managed; edit trustedProxies in the chart)'
  END='# END rv-home-assistant chart'
  BEFORE=$'\n# Loads default set of integrations. Do not remove.\ndefault_config:\n\nautomation: !include automations.yaml\n'
  AFTER=$'sensor:\n  - platform: time_date\n'
}

block() { printf '%s\nhttp:\n  use_x_forwarded_for: true\n  trusted_proxies:\n    - 10.42.0.0/16\n%s\n' "$BEGIN" "$END"; }
same_file() { cmp -s "$1" "$2"; }

@test "removes a block at the end; everything before it is kept byte for byte" {
  { printf '%s\n' "$BEFORE"; block; } > "$CFG"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  [ "$(cat "$CFG"; echo x)" = "$(printf '%s\n' "$BEFORE"; echo x)" ]
  [[ "$output" == *"removed"* ]]
}

@test "removes a block in the middle; the text after it is kept" {
  { printf '%s' "$BEFORE"; block; printf '%s' "$AFTER"; } > "$CFG"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  [ "$(cat "$CFG"; echo x)" = "$(printf '%s%s' "$BEFORE" "$AFTER"; echo x)" ]
}

@test "an unterminated last line after the block is kept as it is" {
  { printf '%s' "$BEFORE"; block; printf 'last: line'; } > "$CFG"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  [ "$(cat "$CFG"; echo x)" = "$(printf '%slast: line' "$BEFORE"; echo x)" ]
}

@test "an END marker with no trailing newline is removed cleanly" {
  { printf '%s' "$BEFORE"; block | head -c -1; } > "$CFG"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  [ "$(cat "$CFG"; echo x)" = "$(printf '%s' "$BEFORE"; echo x)" ]
}

@test "no block: nothing written, mtime unchanged, silent success" {
  printf '%s' "$BEFORE" > "$CFG"
  touch -d @1577836800 "$CFG"; cp -p "$CFG" "$BATS_TEST_TMPDIR/before"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  same_file "$CFG" "$BATS_TEST_TMPDIR/before"
  [ "$(stat -c %Y "$CFG")" = 1577836800 ]
}

@test "the user's own http: key and no block: untouched" {
  printf '%shttp:\n  server_port: 8123\n' "$BEFORE" > "$CFG"; cp "$CFG" "$BATS_TEST_TMPDIR/before"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  same_file "$CFG" "$BATS_TEST_TMPDIR/before"
}

@test "BEGIN without END: unchanged (never truncated), log says why" {
  { printf '%s' "$BEFORE"; printf '%s\nhttp:\n' "$BEGIN"; printf '%s' "$AFTER"; } > "$CFG"; cp "$CFG" "$BATS_TEST_TMPDIR/before"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  same_file "$CFG" "$BATS_TEST_TMPDIR/before"
  [[ "$output" == *"marker"* ]]
}

@test "END before BEGIN, or two blocks: unchanged, log says why" {
  { printf '%s\n' "$END"; printf '%s' "$BEFORE"; printf '%s\n' "$BEGIN"; } > "$CFG"; cp "$CFG" "$BATS_TEST_TMPDIR/b1"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]; same_file "$CFG" "$BATS_TEST_TMPDIR/b1"; [[ "$output" == *"marker"* ]]
  { block; printf '%s' "$BEFORE"; block; } > "$CFG"; cp "$CFG" "$BATS_TEST_TMPDIR/b2"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]; same_file "$CFG" "$BATS_TEST_TMPDIR/b2"; [[ "$output" == *"marker"* ]]
}

@test "missing file: nothing created, exit 0" {
  run sh "$S" "$CFGDIR/nope.yaml"
  [ "$status" -eq 0 ]
  [ ! -e "$CFGDIR/nope.yaml" ]
}

@test "file mode is kept and no temp files are left behind" {
  { printf '%s' "$BEFORE"; block; } > "$CFG"; chmod 640 "$CFG"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$CFG")" = 640 ]
  [ "$(ls -A "$CFGDIR")" = configuration.yaml ]
}

@test "a short write (tail exits 0 but writes less): file unchanged, log says I/O error" {
  { printf '%s' "$BEFORE"; block; printf '%s' "$AFTER"; } > "$CFG"; cp "$CFG" "$BATS_TEST_TMPDIR/before"
  printf '#!/bin/sh\ntail "$@" | head -c 3\nexit 0\n' > "$BATS_TEST_TMPDIR/shorttail"; chmod +x "$BATS_TEST_TMPDIR/shorttail"
  REMOVE_PROXY_TAIL="$BATS_TEST_TMPDIR/shorttail" run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  same_file "$CFG" "$BATS_TEST_TMPDIR/before"
  [[ "$output" == *"I/O error"* ]]
  [ "$(ls -A "$CFGDIR")" = configuration.yaml ]
}

@test "CRLF file: the block is removed, the rest keeps its line endings" {
  { printf 'default_config:\r\n'; block | sed 's/$/\r/'; printf 'x: 1\r\n'; } > "$CFG"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  [ "$(cat "$CFG"; echo x)" = "$(printf 'default_config:\r\nx: 1\r\n'; echo x)" ]
}
