#!/usr/bin/env bats
# scripts/set-mqtt-passwords.sh against stubbed kubectl and openssl.
# Run from the repo root:  bats tests

bats_require_minimum_version 1.5.0

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
  export STUB_APPLY="$BATS_TEST_TMPDIR/applied.yaml"
  : > "$STUB_LOG"
  export PATH="$BATS_TEST_DIRNAME/stubs:$PATH"
}

HEX48='[0-9a-f]{48}'

@test "exists: no change" {
  export STUB_HA_PW=aaaa STUB_LC_PW=bbbb
  run "$REPO/scripts/set-mqtt-passwords.sh"
  [ "$status" -eq 0 ]
  if grep -q ' apply ' "$STUB_LOG"; then false; fi
  if grep -q '^openssl' "$STUB_LOG"; then false; fi
}

@test "missing one key: regenerates both" {
  export STUB_HA_PW=aaaa STUB_LC_PW=
  run "$REPO/scripts/set-mqtt-passwords.sh"
  [ "$status" -eq 0 ]
  grep -q ' apply ' "$STUB_LOG"
  [ "$(grep -c '^openssl rand -hex 24$' "$STUB_LOG")" -eq 2 ]
  grep -q '^  homeassistant-password:' "$STUB_APPLY"
  grep -q '^  librecoach-password:' "$STUB_APPLY"
}

@test "missing: applies a Secret with both keys via stdin" {
  run "$REPO/scripts/set-mqtt-passwords.sh"
  [ "$status" -eq 0 ]
  grep -q 'kubectl apply --server-side --field-manager=set-mqtt-passwords -f -' "$STUB_LOG"
  grep -q '^kind: Secret' "$STUB_APPLY"
  grep -q '^  name: rv-mqtt' "$STUB_APPLY"
  grep -q '^  namespace: rv-lab' "$STUB_APPLY"
  grep -q '^  homeassistant-password:' "$STUB_APPLY"
  grep -q '^  librecoach-password:' "$STUB_APPLY"
}

@test "passwords are 48 hex characters and differ" {
  run "$REPO/scripts/set-mqtt-passwords.sh"
  [ "$status" -eq 0 ]
  ha=$(sed -n 's/^  homeassistant-password: //p' "$STUB_APPLY" | tr -d '"')
  lc=$(sed -n 's/^  librecoach-password: //p' "$STUB_APPLY" | tr -d '"')
  [[ $ha =~ ^$HEX48$ ]]
  [[ $lc =~ ^$HEX48$ ]]
  [ "$ha" != "$lc" ]
}

@test "--rotate replaces both even when they exist" {
  export STUB_HA_PW=aaaa STUB_LC_PW=bbbb
  run "$REPO/scripts/set-mqtt-passwords.sh" --rotate
  [ "$status" -eq 0 ]
  grep -q ' apply ' "$STUB_LOG"
  [ "$(grep -c '^openssl rand -hex 24$' "$STUB_LOG")" -eq 2 ]
  grep -q '^  homeassistant-password:' "$STUB_APPLY"
  grep -q '^  librecoach-password:' "$STUB_APPLY"
}

@test "no password in argv" {
  run "$REPO/scripts/set-mqtt-passwords.sh"
  [ "$status" -eq 0 ]
  pw=$(sed -n 's/^  homeassistant-password: //p' "$STUB_APPLY" | tr -d '"')
  [[ $pw =~ ^$HEX48$ ]]
  if grep -qE "$HEX48" "$STUB_LOG"; then false; fi
}

@test "no password on stdout or stderr" {
  run --separate-stderr "$REPO/scripts/set-mqtt-passwords.sh"
  [ "$status" -eq 0 ]
  if grep -qE "$HEX48" <<<"$output"; then false; fi
  if grep -qE "$HEX48" <<<"$stderr"; then false; fi
  [[ $output == *"rv-mqtt"* ]]
  [[ $output == *"homeassistant"* ]]
}

@test "never uses last-applied: apply is always server-side" {
  run "$REPO/scripts/set-mqtt-passwords.sh" --rotate
  [ "$status" -eq 0 ]
  grep ' apply ' "$STUB_LOG" | grep -q -- '--server-side'
  [ "$(grep ' apply ' "$STUB_LOG" | grep -vc -- '--server-side')" -eq 0 ]
}

@test "cluster unreachable: exit 1 with a message, nothing applied" {
  export STUB_KUBECTL_FAIL=1
  run --separate-stderr "$REPO/scripts/set-mqtt-passwords.sh"
  [ "$status" -eq 1 ]
  [[ $stderr == *"cluster"* ]]
  if grep -q ' apply ' "$STUB_LOG"; then false; fi
}

@test "unknown argument is refused" {
  run "$REPO/scripts/set-mqtt-passwords.sh" --bogus
  [ "$status" -eq 2 ]
}

# Mosquitto reads the passwords at start; the vehicle bridge and Node-RED read their logins at start.
READERS='deploy/rv-home-assistant-mosquitto deploy/rv-home-assistant-vehicle-bridge deploy/rv-home-assistant-node-red'

@test "--rotate restarts everything that reads the passwords, after writing them" {
  export STUB_HA_PW=aaaa STUB_LC_PW=bbbb
  run "$REPO/scripts/set-mqtt-passwords.sh" --rotate
  [ "$status" -eq 0 ]
  grep -qx "kubectl -n rv-lab rollout restart $READERS" "$STUB_LOG"
  grep -q '^kubectl -n rv-lab rollout status deploy/rv-home-assistant-mosquitto ' "$STUB_LOG"
  [ "$(grep -n ' apply ' "$STUB_LOG" | cut -d: -f1)" -lt "$(grep -n 'rollout restart' "$STUB_LOG" | cut -d: -f1)" ]
  [[ "$output" != *"Sync rv-home-assistant in Argo CD"* ]]
}

@test "no change: nothing restarts" {
  export STUB_HA_PW=aaaa STUB_LC_PW=bbbb
  run "$REPO/scripts/set-mqtt-passwords.sh"
  [ "$status" -eq 0 ]
  if grep -q 'rollout' "$STUB_LOG"; then false; fi
}

@test "fresh node (no Deployments yet): the Secret is written and nothing restarts" {
  export STUB_HA_PW= STUB_LC_PW= STUB_NO_DEPLOY=1
  run "$REPO/scripts/set-mqtt-passwords.sh"
  [ "$status" -eq 0 ]
  grep -q ' apply ' "$STUB_LOG"
  if grep -q 'rollout' "$STUB_LOG"; then false; fi
}

@test "Mosquitto not deployed but the others are: they restart, nothing waits on Mosquitto, exit 0" {
  export STUB_HA_PW=aaaa STUB_LC_PW=bbbb STUB_DEPLOYS='rv-home-assistant-vehicle-bridge rv-home-assistant-node-red'
  run "$REPO/scripts/set-mqtt-passwords.sh" --rotate
  [ "$status" -eq 0 ]
  grep -qx 'kubectl -n rv-lab rollout restart deploy/rv-home-assistant-vehicle-bridge deploy/rv-home-assistant-node-red' "$STUB_LOG"
  if grep -q 'rollout status' "$STUB_LOG"; then false; fi
}
