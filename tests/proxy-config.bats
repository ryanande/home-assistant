#!/usr/bin/env bats
# ensure-proxy-config.sh: the managed reverse-proxy block in HA's configuration.yaml.
# Always run through `sh` so a BusyBox sh/awk first on PATH is what gets tested.
# Run from the repo root:  bats tests

bats_require_minimum_version 1.5.0

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  S="$REPO/charts/rv-home-assistant/files/ensure-proxy-config.sh"
  CFGDIR="$BATS_TEST_TMPDIR/cfg"
  mkdir -p "$CFGDIR"
  CFG="$CFGDIR/configuration.yaml"
  export TRUSTED_PROXIES="10.42.0.0/16"
  BEGIN='# BEGIN rv-home-assistant chart: reverse proxy (managed; edit trustedProxies in the chart)'
  END='# END rv-home-assistant chart'
  DEFAULT=$'\n# Loads default set of integrations. Do not remove.\ndefault_config:\n'
}

block() {
  printf '%s\nhttp:\n  use_x_forwarded_for: true\n  trusted_proxies:\n' "$BEGIN"
  for p in "$@"; do printf '    - %s\n' "$p"; done
  printf '%s\n' "$END"
}

@test "appends the managed block to a default config" {
  printf '%s' "$DEFAULT" > "$CFG"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  expected="$(printf '%s' "$DEFAULT"; echo; block 10.42.0.0/16)"
  [ "$(cat "$CFG")" = "$expected" ]
  tail -n 6 "$CFG" | grep -qxF "$BEGIN"
  [ "$(tail -n 1 "$CFG")" = "$END" ]
}

@test "second run leaves the file byte-identical, no write" {
  printf '%s' "$DEFAULT" > "$CFG"
  sh "$S" "$CFG"
  touch -d @1577836800 "$CFG"
  cp -p "$CFG" "$BATS_TEST_TMPDIR/before"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  cmp "$CFG" "$BATS_TEST_TMPDIR/before"
  [ "$(stat -c %Y "$CFG")" = "$(stat -c %Y "$BATS_TEST_TMPDIR/before")" ]
  [ "$(stat -c %Y "$CFG")" = 1577836800 ]
}

@test "a changed TRUSTED_PROXIES replaces the block's list, rest untouched" {
  printf '%s' "$DEFAULT" > "$CFG"
  sh "$S" "$CFG"
  TRUSTED_PROXIES="10.42.0.0/16 192.168.50.0/24" run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  [ "$(cat "$CFG")" = "$(printf '%s' "$DEFAULT"; echo; block 10.42.0.0/16 192.168.50.0/24)" ]
  [ "$(grep -c "$END" "$CFG")" -eq 1 ]
  [ "$(grep -c 'BEGIN rv-home' "$CFG")" -eq 1 ]
}

@test "text after a mid-file block is kept" {
  { printf 'a: 1\n'; block 10.0.0.0/8; printf 'b: 2\n'; } > "$CFG"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  grep -qx 'a: 1' "$CFG"
  grep -qx 'b: 2' "$CFG"
  grep -qx '    - 10.42.0.0/16' "$CFG"
  ! grep -q '10.0.0.0/8' "$CFG"
}

@test "user's own http: outside the block: file unchanged, log says why" {
  printf 'default_config:\nhttp:\n  server_port: 8123\n' > "$CFG"
  cp -p "$CFG" "$BATS_TEST_TMPDIR/before"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  cmp "$CFG" "$BATS_TEST_TMPDIR/before"
  [[ "$output" == *"http:"* ]]
  [[ "$output" == *"leaving"* ]]
}

@test "user's http: plus a managed block: file unchanged" {
  { printf 'http:\n  server_port: 8123\n'; block 10.42.0.0/16; } > "$CFG"
  cp -p "$CFG" "$BATS_TEST_TMPDIR/before"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  cmp "$CFG" "$BATS_TEST_TMPDIR/before"
  [[ "$output" == *"http:"* ]]
}

@test "BEGIN without END: file unchanged (never truncated), log says why" {
  printf 'a: 1\n%s\nhttp:\n  use_x_forwarded_for: true\nlater: keep-me\n' "$BEGIN" > "$CFG"
  cp -p "$CFG" "$BATS_TEST_TMPDIR/before"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  cmp "$CFG" "$BATS_TEST_TMPDIR/before"
  [[ "$output" == *"BEGIN"* ]]
  [[ "$output" == *"leaving"* ]]
}

@test "END without BEGIN: file unchanged, log says why" {
  printf 'a: 1\n%s\nb: 2\n' "$END" > "$CFG"
  cp -p "$CFG" "$BATS_TEST_TMPDIR/before"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  cmp "$CFG" "$BATS_TEST_TMPDIR/before"
  [[ "$output" == *"END"* ]]
}

@test "END before BEGIN: file unchanged" {
  printf '%s\nmid: 1\n%s\n' "$END" "$BEGIN" > "$CFG"
  cp -p "$CFG" "$BATS_TEST_TMPDIR/before"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  cmp "$CFG" "$BATS_TEST_TMPDIR/before"
}

@test "two blocks: file unchanged, log says why" {
  { block 10.42.0.0/16; printf 'x: 1\n'; block 10.42.0.0/16; } > "$CFG"
  cp -p "$CFG" "$BATS_TEST_TMPDIR/before"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  cmp "$CFG" "$BATS_TEST_TMPDIR/before"
  [[ "$output" == *"more than one"* ]]
}

@test "missing file: nothing created, exit 0" {
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  [ -z "$(ls -A "$CFGDIR")" ]
}

@test "file without trailing newline gets one before the block" {
  printf 'default_config:' > "$CFG"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  [ "$(head -n 1 "$CFG")" = "default_config:" ]
  [ "$(tail -n 1 "$CFG")" = "$END" ]
}

@test "no temp files are left behind, file mode is kept" {
  printf '%s' "$DEFAULT" > "$CFG"
  chmod 640 "$CFG"
  sh "$S" "$CFG"
  [ "$(ls -A "$CFGDIR")" = "configuration.yaml" ]
  [ "$(stat -c %a "$CFG")" = "640" ]
}

@test "empty TRUSTED_PROXIES: file unchanged, log says why" {
  printf '%s' "$DEFAULT" > "$CFG"
  cp -p "$CFG" "$BATS_TEST_TMPDIR/before"
  TRUSTED_PROXIES="" run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  cmp "$CFG" "$BATS_TEST_TMPDIR/before"
  [[ "$output" == *"TRUSTED_PROXIES"* ]]
}

# BusyBox awk exits 0 even when its output could not be written (ENOSPC); a fake awk that
# silently writes a short result and exits 0 stands in for that.
fake_awk() {
  FAKEBIN="$BATS_TEST_TMPDIR/fakebin"
  mkdir -p "$FAKEBIN"
  cat > "$FAKEBIN/awk" <<'FAKE'
#!/bin/sh
for last; do :; done
head -n 1 "$last"
exit 0
FAKE
  chmod +x "$FAKEBIN/awk"
  # BusyBox sh may run its own awk applet instead of searching PATH, so pass it explicitly.
  export ENSURE_PROXY_AWK="$FAKEBIN/awk"
}

@test "short awk output with exit 0 (no managed block): file unchanged, log says I/O error" {
  printf 'a: 1\nb: 2\nc: 3\n' > "$CFG"
  cp -p "$CFG" "$BATS_TEST_TMPDIR/before"
  fake_awk
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  cmp "$CFG" "$BATS_TEST_TMPDIR/before"
  [[ "$output" == *"could not process"* ]]
  [[ "$output" == *"I/O error"* ]]
  [ "$(ls -A "$CFGDIR")" = "configuration.yaml" ]
}

@test "short awk output with exit 0 (managed block present): file unchanged, log says I/O error" {
  { printf 'a: 1\nb: 2\n'; block 10.0.0.0/8; printf 'c: 3\n'; } > "$CFG"
  cp -p "$CFG" "$BATS_TEST_TMPDIR/before"
  fake_awk
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  cmp "$CFG" "$BATS_TEST_TMPDIR/before"
  [[ "$output" == *"could not process"* ]]
}

@test "a deliberate marker problem is reported as a marker problem, not I/O" {
  printf '%s\nmid: 1\n%s\n' "$END" "$BEGIN" > "$CFG"
  run sh "$S" "$CFG"
  [[ "$output" == *"marker"* ]]
  [[ "$output" != *"I/O error"* ]]
}

@test "mid-line cut that keeps the line count: file unchanged, log says I/O error" {
  printf 'a: 1\nautomation: !include automations.yaml\n' > "$CFG"
  cp -p "$CFG" "$BATS_TEST_TMPDIR/before"
  FAKEBIN="$BATS_TEST_TMPDIR/fakebin"; mkdir -p "$FAKEBIN"
  cat > "$FAKEBIN/awk" <<'FAKE'
#!/bin/sh
for last; do :; done
sed 's/!include automations.yaml/!inc/' "$last"
exit 0
FAKE
  chmod +x "$FAKEBIN/awk"
  export ENSURE_PROXY_AWK="$FAKEBIN/awk"
  run sh "$S" "$CFG"
  [ "$status" -eq 0 ]
  cmp "$CFG" "$BATS_TEST_TMPDIR/before"
  [[ "$output" == *"I/O error"* ]]
  [[ "$output" != *"updated"* ]]
}

@test "no false positives: CRLF, empty file, block at end, unterminated last line, unterminated END" {
  printf 'a: 1\r\nb: 2\r\n' > "$CFG"
  run sh "$S" "$CFG"; [[ "$output" == *"updated"* ]]
  grep -q $'^a: 1\r$' "$CFG"
  : > "$CFG"
  run sh "$S" "$CFG"; [[ "$output" == *"updated"* ]]
  [ "$(head -n 1 "$CFG")" = "$BEGIN" ]
  run sh "$S" "$CFG"; [[ "$output" == *"already current"* ]]
  printf 'a: 1\n%s' "$(block 10.0.0.0/8)" > "$CFG"   # END has no trailing newline
  run sh "$S" "$CFG"; [[ "$output" == *"updated"* ]]
  printf 'a: 1\n%s\nlast: no-newline' "$(block 10.0.0.0/8)" > "$CFG"
  run sh "$S" "$CFG"; [[ "$output" == *"updated"* ]]
  grep -qx 'last: no-newline' "$CFG"
  printf 'x: 1' > "$CFG"
  run sh "$S" "$CFG"; [[ "$output" == *"updated"* ]]
}
