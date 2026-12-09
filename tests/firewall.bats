#!/usr/bin/env bats
# bootstrap.sh `firewall` against the ufw and ip stubs; nothing touches the host.
# Run from the repo root:  bats tests

bats_require_minimum_version 1.5.0

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
  : > "$STUB_LOG"
  unset LAN_CIDR STUB_IP_DEV STUB_IP_ADDR
}

fw() {
  run env PATH="$BATS_TEST_DIRNAME/stubs:$PATH" STUB_LOG="$STUB_LOG" "$@" \
    bash -c 'source "$1" && firewall' _ "$REPO/bootstrap.sh"
  echo "$output"
}

line() { grep -nxF "$1" "$STUB_LOG" | head -1 | cut -d: -f1; }

@test "firewall with LAN_CIDR adds LAN rules then deletes the any-source ones" {
  fw LAN_CIDR=192.168.50.0/24
  [ "$status" -eq 0 ]
  for p in 22 8123 8443; do
    add="$(line "ufw allow from 192.168.50.0/24 to any port $p proto tcp comment $(case $p in 22) echo SSH;; 8123) echo Home Assistant;; 8443) echo Argo CD;; esac)")"
    del="$(line "ufw delete allow $p/tcp")"
    [ -n "$add" ]; [ -n "$del" ]; [ "$add" -lt "$del" ]
  done
  # the any-source allows are gone from the add list
  run ! grep -qE '^ufw allow (22|8123|8443)/tcp' "$STUB_LOG"
  grep -qx 'ufw allow from 10.42.0.0/16 comment K3s pods' "$STUB_LOG"
  grep -qx 'ufw allow from 10.43.0.0/16 comment K3s services' "$STUB_LOG"
  # every delete comes after every LAN add (never a window with no SSH rule)
  last_add="$(grep -n '^ufw allow from 192.168.50.0/24' "$STUB_LOG" | tail -1 | cut -d: -f1)"
  first_del="$(grep -n '^ufw delete' "$STUB_LOG" | head -1 | cut -d: -f1)"
  [ "$last_add" -lt "$first_del" ]
}

@test "firewall derives the LAN from the default route's interface" {
  fw STUB_IP_DEV=enp3s0 STUB_IP_ADDR=192.168.50.87/24
  [ "$status" -eq 0 ]
  grep -qx 'ufw allow from 192.168.50.0/24 to any port 22 proto tcp comment SSH' "$STUB_LOG"
  grep -qx 'ufw delete allow 22/tcp' "$STUB_LOG"
}

@test "firewall derives the network of a /22" {
  fw STUB_IP_DEV=eth0 STUB_IP_ADDR=10.1.7.9/22
  [ "$status" -eq 0 ]
  grep -qx 'ufw allow from 10.1.4.0/22 to any port 8123 proto tcp comment Home Assistant' "$STUB_LOG"
}

@test "firewall without a subnet warns and changes nothing" {
  fw STUB_IP_DEV=
  [ "$status" -eq 0 ]
  [[ "$output" == *"no LAN subnet"* ]]
  run ! grep -qE '^ufw (delete|allow .* port)' "$STUB_LOG"
}

@test "firewall with ufw inactive does nothing" {
  fw LAN_CIDR=192.168.50.0/24 STUB_UFW_INACTIVE=1
  [ "$status" -eq 0 ]
  run ! grep -qE '^ufw (delete|allow .* port)' "$STUB_LOG"
}
