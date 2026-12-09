#!/usr/bin/env bats
# bootstrap.sh `firewall` against the ufw and ip stubs; nothing touches the host.
# Run from the repo root:  bats tests

bats_require_minimum_version 1.5.0

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
  : > "$STUB_LOG"
  unset LAN_CIDR STUB_IP_DEV STUB_IP_ADDR STUB_UFW_FAIL_ALLOW STUB_UFW_LISTING
  export ROOT="$BATS_TEST_TMPDIR/root"
  mkdir -p "$ROOT/sys/class/net/lo"
  # a ufw listing with the any-source rules and the LAN rules, as `ufw status` prints them
  LISTING="$BATS_TEST_TMPDIR/listing"
  cat > "$LISTING" <<'L'
22/tcp                     ALLOW       Anywhere                   # SSH
8123/tcp                   ALLOW       Anywhere                   # Home Assistant
8443/tcp                   ALLOW       Anywhere                   # Argo CD
22/tcp                     ALLOW       192.168.50.0/24            # SSH
8123/tcp                   ALLOW       192.168.50.0/24            # Home Assistant
8443/tcp                   ALLOW       192.168.50.0/24            # Argo CD
22/tcp (v6)                ALLOW       Anywhere (v6)              # SSH
L
}

mknet() { mkdir -p "$ROOT/sys/class/net/$1"; [[ ${2:-} != wireless ]] || mkdir -p "$ROOT/sys/class/net/$1/wireless"; }

fw() {
  run env PATH="$BATS_TEST_DIRNAME/stubs:$PATH" STUB_LOG="$STUB_LOG" ROOT="$ROOT" "$@" \
    bash -c 'source "$1" && firewall' _ "$REPO/bootstrap.sh"
  echo "$output"
}

line() { grep -nxF "$1" "$STUB_LOG" | head -1 | cut -d: -f1; }
no_app_rules() { run ! grep -qE '^ufw (delete|allow .* port)' "$STUB_LOG"; }

@test "firewall with LAN_CIDR adds LAN rules then deletes the any-source ones" {
  fw LAN_CIDR=192.168.50.0/24 STUB_UFW_LISTING="$LISTING"
  [ "$status" -eq 0 ]
  for p in 22 8123 8443; do
    case $p in 22) c=SSH;; 8123) c='Home Assistant';; 8443) c='Argo CD';; esac
    add="$(line "ufw allow from 192.168.50.0/24 to any port $p proto tcp comment $c")"
    del="$(line "ufw delete allow $p/tcp")"
    [ -n "$add" ]; [ -n "$del" ]; [ "$add" -lt "$del" ]
  done
  run ! grep -qE '^ufw allow (22|8123|8443)/tcp' "$STUB_LOG"
  grep -qx 'ufw allow from 10.42.0.0/16 comment K3s pods' "$STUB_LOG"
  grep -qx 'ufw allow from 10.43.0.0/16 comment K3s services' "$STUB_LOG"
  last_add="$(grep -n '^ufw allow from 192.168.50.0/24' "$STUB_LOG" | tail -1 | cut -d: -f1)"
  first_del="$(grep -n '^ufw delete' "$STUB_LOG" | head -1 | cut -d: -f1)"
  [ "$last_add" -lt "$first_del" ]
}

@test "wired subnet derived: LAN rules added, then the any-source ones deleted" {
  mknet enp3s0
  fw STUB_IP_DEV=enp3s0 STUB_IP_ADDR=192.168.50.87/24 STUB_UFW_LISTING="$LISTING"
  [ "$status" -eq 0 ]
  grep -qx 'ufw allow from 192.168.50.0/24 to any port 22 proto tcp comment SSH' "$STUB_LOG"
  [ "$(line 'ufw allow from 192.168.50.0/24 to any port 22 proto tcp comment SSH')" -lt "$(line 'ufw delete allow 22/tcp')" ]
}

@test "derives the network of a /22" {
  mknet eth0
  fw STUB_IP_DEV=eth0 STUB_IP_ADDR=10.1.7.9/22
  [ "$status" -eq 0 ]
  grep -qx 'ufw allow from 10.1.4.0/22 to any port 8123 proto tcp comment Home Assistant' "$STUB_LOG"
}

@test "default route on Wi-Fi with no wired subnet: no adds, no deletes" {
  mknet wlan0 wireless
  mknet enp3s0   # wired, link down, no address
  fw STUB_IP_DEV=wlan0 STUB_IP_ADDR=172.16.4.20/24 STUB_UFW_LISTING="$LISTING"
  [ "$status" -eq 0 ]
  [[ "$output" == *"no wired IPv4 subnet"* ]]
  no_app_rules
}

@test "virtual interfaces are never the LAN" {
  mknet cni0; mknet docker0; mknet flannel.1
  fw STUB_IP_DEV=cni0 STUB_IP_ADDR=10.42.0.1/24
  [[ "$output" == *"no wired IPv4 subnet"* ]]
  no_app_rules
}

@test "a link-local, /32 or /0 wired address is not the LAN: no adds, no deletes" {
  mknet enp3s0
  for addr in 169.254.10.5/16 192.168.50.87/32 192.168.50.87/0; do
    : > "$STUB_LOG"
    fw STUB_IP_DEV=enp3s0 STUB_IP_ADDR="$addr" STUB_UFW_LISTING="$LISTING"
    [ "$status" -eq 0 ]
    [[ "$output" == *"not a usable LAN subnet"* ]]
    [[ "$output" == *"no wired IPv4 subnet"* ]]
    no_app_rules
  done
}

@test "LAN_CIDR that is link-local, /32 or /0 is treated as none: no adds, no deletes" {
  for c in 169.254.0.0/16 192.168.50.87/32 0.0.0.0/0; do
    : > "$STUB_LOG"
    fw LAN_CIDR="$c" STUB_UFW_LISTING="$LISTING"
    [ "$status" -eq 0 ]
    [[ "$output" == *"LAN_CIDR=$c is not a usable LAN subnet"* ]]
    no_app_rules
  done
}

@test "firewall without any subnet warns and changes nothing" {
  fw
  [ "$status" -eq 0 ]
  [[ "$output" == *"no wired IPv4 subnet"* ]]
  no_app_rules
}

@test "a failing ufw allow prevents the deletes" {
  fw LAN_CIDR=192.168.50.0/24 STUB_UFW_LISTING="$LISTING" STUB_UFW_FAIL_ALLOW=1
  [[ "$output" == *"any-source rules kept"* ]]
  run ! grep -q '^ufw delete' "$STUB_LOG"
}

@test "LAN rule absent from ufw status: that port's any-source rule is kept" {
  grep -v '^22/tcp  *ALLOW  *192' "$LISTING" > "$LISTING.2"
  fw LAN_CIDR=192.168.50.0/24 STUB_UFW_LISTING="$LISTING.2"
  [ "$status" -eq 0 ]
  [[ "$output" == *"does not list 22/tcp from 192.168.50.0/24"* ]]
  run ! grep -qx 'ufw delete allow 22/tcp' "$STUB_LOG"
  grep -qx 'ufw delete allow 8123/tcp' "$STUB_LOG"
}

@test "firewall with ufw inactive does nothing" {
  fw LAN_CIDR=192.168.50.0/24 STUB_UFW_INACTIVE=1
  [ "$status" -eq 0 ]
  no_app_rules
}
