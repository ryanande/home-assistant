#!/usr/bin/env bats
# scripts/set-ha-token.sh against stubbed kubectl. The token must never be in any command's arguments
# (readable with ps while it runs) nor in the Secret's last-applied annotation.
# Run from the repo root:  bats tests

bats_require_minimum_version 1.5.0

TOKEN='eyJ.secret-token-value.sig'

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
  export STUB_APPLY="$BATS_TEST_TMPDIR/applied.yaml"
  : > "$STUB_LOG"
  export PATH="$BATS_TEST_DIRNAME/stubs:$PATH"
}

@test "the token never appears in any command's arguments" {
  HA_TOKEN="$TOKEN" run "$REPO/scripts/set-ha-token.sh"
  [ "$status" -eq 0 ]
  [ -s "$STUB_LOG" ]
  if grep -qF "$TOKEN" "$STUB_LOG"; then false; fi
}

@test "the Secret is applied server-side from stdin, holding the token" {
  HA_TOKEN="$TOKEN" run "$REPO/scripts/set-ha-token.sh"
  [ "$status" -eq 0 ]
  grep -qx 'kubectl apply --server-side --force-conflicts --field-manager=set-ha-token -f -' "$STUB_LOG"
  grep -qx 'kind: Secret' "$STUB_APPLY"
  grep -qx '  name: librecoach-ha-token' "$STUB_APPLY"
  grep -qx "  token: \"$TOKEN\"" "$STUB_APPLY"
}

@test "a copy of an older token in the last-applied annotation is removed" {
  HA_TOKEN="$TOKEN" run "$REPO/scripts/set-ha-token.sh"
  [ "$status" -eq 0 ]
  grep -qx 'kubectl -n rv-lab annotate secret librecoach-ha-token kubectl.kubernetes.io/last-applied-configuration-' "$STUB_LOG"
  if grep -q -- '--from-literal\|create secret' "$STUB_LOG"; then false; fi
}

@test "both consumers restart after the Secret is written" {
  HA_TOKEN="$TOKEN" run "$REPO/scripts/set-ha-token.sh"
  [ "$status" -eq 0 ]
  grep -qx 'kubectl -n rv-lab rollout restart deploy/rv-home-assistant-node-red deploy/rv-home-assistant-vehicle-bridge' "$STUB_LOG"
  [ "$(grep -n ' apply ' "$STUB_LOG" | cut -d: -f1)" -lt "$(grep -n 'rollout restart' "$STUB_LOG" | cut -d: -f1)" ]
}

@test "no token: exit 1, nothing applied" {
  HA_TOKEN= run "$REPO/scripts/set-ha-token.sh" </dev/null
  [ "$status" -eq 1 ]
  if grep -q ' apply ' "$STUB_LOG"; then false; fi
}

@test "a token with characters a JWT never has is refused before anything is applied" {
  HA_TOKEN='abc"def' run "$REPO/scripts/set-ha-token.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"does not look like a Home Assistant token"* ]]
  if grep -q ' apply ' "$STUB_LOG"; then false; fi
}

@test "the old annotation cannot be removed: a warning, the Secret is still written" {
  STUB_ANNOTATE_FAIL=1 HA_TOKEN="$TOKEN" run "$REPO/scripts/set-ha-token.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"last-applied"* ]]
  if grep -qF "$TOKEN" <<<"$output"; then false; fi
}
