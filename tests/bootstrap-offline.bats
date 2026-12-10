#!/usr/bin/env bats
# Offline-bundle mode and --adopt in bootstrap.sh, against stubs only:
# nothing here runs real k3s, kubectl, helm, systemctl or apt.
# Run from the repo root:  bats tests

bats_require_minimum_version 1.5.0

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
  export VALUES_CAPTURE="$BATS_TEST_TMPDIR/values.json"
  : > "$STUB_LOG"

  # A fake offline bundle with the layout node-backup writes.
  B="$BATS_TEST_TMPDIR/bundle"
  mkdir -p "$B/k3s" "$B/images" "$B/charts" "$B/bin" "$B/deps"
  printf 'K3S_VERSION=v1.34.1+k3s1\nARGOCD_CHART_VERSION=10.9.6\nHELM_VERSION=v3.19.0\n' > "$B/MANIFEST"
  echo k3s-binary > "$B/k3s/k3s"
  echo airgap > "$B/k3s/k3s-airgap-images-amd64.tar.zst"
  # The installer records the INSTALL_K3S_* settings it was run with.
  printf '#!/bin/sh\nenv | grep "^INSTALL_K3S_" | sort | sed "s/^/install.sh /" >> "%s"\necho "install.sh $*" >> "%s"\n' \
    "$STUB_LOG" "$STUB_LOG" > "$B/k3s/install.sh"
  echo images > "$B/images/cluster.tar"
  echo fake-argo-cd-chart > "$B/charts/argo-cd-10.9.6.tgz"
  printf '#!/bin/sh\necho "bundle helm $*" >> "%s"\n' "$STUB_LOG" > "$B/bin/helm"
  mkdir -p "$BATS_TEST_TMPDIR/nr/node_modules/node-red-contrib-home-assistant-websocket" "$BATS_TEST_TMPDIR/nr/.npm"
  tar -czf "$B/deps/node-red-modules.tgz" -C "$BATS_TEST_TMPDIR/nr" node_modules .npm
  # node-backup's PART=<path> <sha256> lines
  (cd "$B" && find . -type f ! -name MANIFEST | sed 's|^\./||' | sort | while read -r f; do
    echo "PART=$f $(sha256sum "$f" | cut -d' ' -f1)"; done) >> "$B/MANIFEST"

  export ROOT="$BATS_TEST_TMPDIR/root"
  export STUB_PV_PATH=/opt/local-path-provisioner/pvc-1234_rv-lab_rv-home-assistant-node-red
  mkdir -p "$ROOT/var/lib/rancher/k3s/server/manifests" "$ROOT/usr/local/bin" "$ROOT/etc/sysctl.d" \
           "$ROOT$STUB_PV_PATH"
  M="$ROOT/var/lib/rancher/k3s/server/manifests"

  unset OFFLINE_BUNDLE SUDO_USER
  export WAIT_TIMEOUT=0

  # shellcheck source=../bootstrap.sh
  source "$REPO/bootstrap.sh"
  # bootstrap.sh's ERR trap is for real runs (see strict); the stubs must come first in PATH.
  trap - ERR
  PATH="$BATS_TEST_DIRNAME/stubs:$PATH"
}

# bats' `run` switches errexit and the ERR trap off. strict turns them back on,
# as in a real bootstrap.sh run, so any failing command fails the step.
strict() {
  set -Eeuo pipefail
  trap 'die "failed at line $LINENO: $BASH_COMMAND"' ERR
  "$@"
}

@test "offline preflight does not contact get.k3s.io" {
  die() { echo "die: $*" >&2; }   # get past the root check on a test machine
  OFFLINE_BUNDLE="$B" run strict preflight
  [ "$status" -eq 0 ]
  run ! grep -q 'get.k3s.io' "$STUB_LOG"
}

@test "offline preflight rejects a bundle file that does not match its MANIFEST checksum" {
  die() { echo "die: $*" >&2; [[ $* != *bundle* ]] || exit 1; }
  echo tampered >> "$B/k3s/install.sh"
  OFFLINE_BUNDLE="$B" run strict preflight
  [ "$status" -ne 0 ]; [[ $output == *"k3s/install.sh does not match its MANIFEST checksum"* ]]
}

@test "offline preflight rejects a bundle file the MANIFEST has no checksum for" {
  die() { echo "die: $*" >&2; [[ $* != *bundle* ]] || exit 1; }
  sed -i '/^PART=bin\/helm /d' "$B/MANIFEST"
  OFFLINE_BUNDLE="$B" run strict preflight
  [ "$status" -ne 0 ]; [[ $output == *"no checksum for bin/helm"* ]]
}

@test "online preflight still checks get.k3s.io (stub sanity)" {
  die() { echo "die: $*" >&2; }
  run strict preflight
  [ "$status" -eq 0 ]
  grep -q 'curl .*https://get.k3s.io' "$STUB_LOG"
}

@test "offline preflight rejects an incomplete bundle" {
  die() { echo "die: $*" >&2; [[ $* != *bundle* ]] || exit 1; }   # only the bundle check is fatal
  rm "$B/images/cluster.tar"
  OFFLINE_BUNDLE="$B" run strict preflight
  [ "$status" -ne 0 ]
  [[ $output == *images/cluster.tar* ]]
}

@test "offline base_system skips apt-get update but installs packages" {
  OFFLINE_BUNDLE="$B" run strict base_system
  [ "$status" -eq 0 ]
  run ! grep -q '^apt-get update' "$STUB_LOG"
  grep -q '^apt-get install .*curl git jq' "$STUB_LOG"
}

@test "online base_system still runs apt-get update" {
  run strict base_system
  [ "$status" -eq 0 ]
  grep -q '^apt-get update' "$STUB_LOG"
}

@test "offline k3s install uses the air-gap path" {
  OFFLINE_BUNDLE="$B" run strict install_k3s
  [ "$status" -eq 0 ]
  grep -q 'INSTALL_K3S_SKIP_DOWNLOAD=true' "$STUB_LOG"
  grep -qx 'install.sh INSTALL_K3S_VERSION=v1.34.1+k3s1' "$STUB_LOG"
  grep -qx 'install.sh server' "$STUB_LOG"
  run ! grep -q '^curl' "$STUB_LOG"
  [ -f "$ROOT/var/lib/rancher/k3s/agent/images/cluster.tar" ]
  [ -f "$ROOT/var/lib/rancher/k3s/agent/images/k3s-airgap-images-amd64.tar.zst" ]
  [ -x "$ROOT/usr/local/bin/k3s" ]
}

@test "offline k3s install refuses a MANIFEST without K3S_VERSION" {
  sed -i '/^K3S_VERSION=/d' "$B/MANIFEST"
  OFFLINE_BUNDLE="$B" run strict install_k3s
  [ "$status" -ne 0 ]
  run ! grep -q 'INSTALL_K3S_SKIP_DOWNLOAD' "$STUB_LOG"
}

@test "offline k3s install leaves a running K3s alone" {
  STUB_K3S_ACTIVE=1 OFFLINE_BUNDLE="$B" run strict install_k3s
  [ "$status" -eq 0 ]
  run ! grep -q '^install.sh' "$STUB_LOG"
  [ ! -e "$ROOT/var/lib/rancher/k3s/agent/images/cluster.tar" ]
}

@test "offline Argo CD manifest serves the bundled chart from K3s static charts" {
  OFFLINE_BUNDLE="$B" run strict install_argocd_manifest_only
  [ "$status" -eq 0 ]
  grep -qx '  chart: https://%{KUBERNETES_API}%/static/charts/argo-cd-10.9.6.tgz' "$M/argocd.yaml"
  run ! grep -q 'argoproj.github.io' "$M/argocd.yaml"
  run ! grep -q 'chartContent:' "$M/argocd.yaml"
  run ! grep -Eq '^  (repo|version):' "$M/argocd.yaml"
  cmp "$B/charts/argo-cd-10.9.6.tgz" "$ROOT/var/lib/rancher/k3s/server/static/charts/argo-cd-10.9.6.tgz"
  [ "$(stat -c %a "$ROOT/var/lib/rancher/k3s/server/static/charts/argo-cd-10.9.6.tgz")" = 644 ]
  # Everything else in the HelmChart is the repo file, line for line.
  diff <(grep -Ev '^  (repo|chart|version):|^  # renovate:' "$REPO/gitops/argocd/argocd-install.yaml") \
       <(grep -Ev '^  chart:' "$M/argocd.yaml")
}

@test "online Argo CD manifest is the repo file, unchanged" {
  run strict install_argocd_manifest_only
  [ "$status" -eq 0 ]
  cmp "$REPO/gitops/argocd/argocd-install.yaml" "$M/argocd.yaml"
}

@test "Argo CD manifest is written even before K3s has made its manifests dir (online and offline)" {
  rm -rf "$M"
  run strict install_argocd_manifest_only
  [ "$status" -eq 0 ]
  cmp "$REPO/gitops/argocd/argocd-install.yaml" "$M/argocd.yaml"
  rm -rf "$M"
  OFFLINE_BUNDLE="$B" run strict install_argocd_manifest_only
  [ "$status" -eq 0 ]
  [ -s "$M/argocd.yaml" ]
}

@test "offline deploy installs the chart with Argo's values" {
  OFFLINE_BUNDLE="$B" run strict deploy_apps
  [ "$status" -eq 0 ]
  grep -q '^helm upgrade --install rv-home-assistant .*charts/rv-home-assistant -n rv-lab' "$STUB_LOG"
  # The LibreCoach version Argo CD's Application pins (Renovate bumps it), not a copy of it here.
  v=$(grep -A1 'depName=ghcr.io/backroads4me/amd64-librecoach' "$REPO/gitops/argocd/apps/rv-home-assistant.yaml" | sed -n 's/^ *version: "\(.*\)"$/\1/p')
  [ -n "$v" ]
  grep -qF "\"version\": \"$v\"" "$VALUES_CAPTURE"
  [ -x "$ROOT/usr/local/bin/helm" ]
  run ! grep -q 'root-app.yaml' "$STUB_LOG"
  run ! grep -q 'sync.status' "$STUB_LOG"
}

@test "offline deploy seeds Node-RED's modules once and restarts its pod" {
  OFFLINE_BUNDLE="$B" run strict deploy_apps
  [ "$status" -eq 0 ]
  [ -d "$ROOT$STUB_PV_PATH/node_modules/node-red-contrib-home-assistant-websocket" ]
  [ -d "$ROOT$STUB_PV_PATH/.npm" ]
  grep -q '^kubectl -n rv-lab delete pod -l .*component=node-red' "$STUB_LOG"

  : > "$STUB_LOG"
  OFFLINE_BUNDLE="$B" run strict deploy_apps
  [ "$status" -eq 0 ]
  run ! grep -q 'delete pod' "$STUB_LOG"
}

@test "offline deploy seeds Node-RED's modules over a partial node_modules" {
  # A failed offline npm install can leave node_modules without the module
  # the npm-install init container's fallback looks for.
  mkdir -p "$ROOT$STUB_PV_PATH/node_modules/some-partial-module"
  OFFLINE_BUNDLE="$B" run strict deploy_apps
  [ "$status" -eq 0 ]
  [ -d "$ROOT$STUB_PV_PATH/node_modules/node-red-contrib-home-assistant-websocket" ]
  grep -q '^kubectl -n rv-lab delete pod -l .*component=node-red' "$STUB_LOG"
}

@test "online deploy is unchanged (applies root app)" {
  run strict deploy_apps
  [ "$status" -eq 0 ]
  grep -q 'kubectl apply -f .*root-app.yaml' "$STUB_LOG"
  grep -q 'sync.status' "$STUB_LOG"
  run ! grep -q '^helm' "$STUB_LOG"
}

@test "--adopt applies the root app, then removes Helm's release records" {
  run strict adopt
  [ "$status" -eq 0 ]
  apply=$(grep -n 'kubectl apply -f .*root-app.yaml' "$STUB_LOG" | cut -d: -f1)
  synced=$(grep -n 'get application rv-home-assistant .*sync.status' "$STUB_LOG" | head -1 | cut -d: -f1)
  del=$(grep -n 'kubectl -n rv-lab delete secret -l owner=helm,name=rv-home-assistant' "$STUB_LOG" | cut -d: -f1)
  [ -n "$apply" ] && [ -n "$synced" ] && [ -n "$del" ]
  [ "$apply" -lt "$synced" ] && [ "$synced" -lt "$del" ]
}

@test "--adopt keeps Helm's release records until Argo CD has synced" {
  STUB_SYNC=OutOfSync run strict adopt
  [ "$status" -ne 0 ]
  run ! grep -q 'delete secret' "$STUB_LOG"
}

@test "--adopt refuses to run in offline mode" {
  OFFLINE_BUNDLE="$B" run strict adopt
  [ "$status" -ne 0 ]
  run ! grep -q 'root-app.yaml' "$STUB_LOG"
}

@test "sourced as notlost-libre's rebuild.sh firewall stage does, only the firewall step runs" {
  # a fresh shell, like rebuild.sh: bash -c 'source bootstrap.sh && firewall' with OFFLINE_BUNDLE set
  run env PATH="$BATS_TEST_DIRNAME/stubs:$PATH" OFFLINE_BUNDLE="$B" STUB_LOG="$STUB_LOG" LAN_CIDR=192.168.50.0/24 \
    bash -c 'source "$1" && firewall' _ "$REPO/bootstrap.sh"
  echo "$output"; [ "$status" -eq 0 ]
  grep -qx 'ufw allow from 192.168.50.0/24 to any port 8123 proto tcp comment Home Assistant' "$STUB_LOG"
  grep -qx 'ufw allow from 192.168.50.0/24 to any port 8443 proto tcp comment Argo CD' "$STUB_LOG"
  grep -qx 'ufw allow from 10.42.0.0/16 comment K3s pods' "$STUB_LOG"
  # main did not run: no preflight, packages, K3s or kubectl
  [[ "$output" != *Preflight* ]]
  run ! grep -qE '^(apt-get|curl|k3s|kubectl|helm|systemctl|timedatectl) ' "$STUB_LOG"
}

@test "deploy makes the MQTT logins before the apps start" {
  OFFLINE_BUNDLE="$B" run strict deploy_apps
  [ "$status" -eq 0 ]
  secret=$(grep -n 'get secret rv-mqtt' "$STUB_LOG" | head -1 | cut -d: -f1)
  helm=$(grep -n '^helm upgrade --install' "$STUB_LOG" | head -1 | cut -d: -f1)
  [ -n "$secret" ] && [ -n "$helm" ]
  [ "$secret" -lt "$helm" ]
  : > "$STUB_LOG"
  run strict deploy_apps
  [ "$status" -eq 0 ]
  secret=$(grep -n 'get secret rv-mqtt' "$STUB_LOG" | head -1 | cut -d: -f1)
  root=$(grep -n 'apply -f .*root-app.yaml' "$STUB_LOG" | head -1 | cut -d: -f1)
  [ -n "$secret" ] && [ -n "$root" ]
  [ "$secret" -lt "$root" ]
}

@test "summary warns while the initial secret exists" {
  STUB_ARGOCD_PW=s3cretpw run strict summary
  [ "$status" -eq 0 ]
  [[ $output == *"WARNING"*"first-run"* ]]
  [[ $output == *"argocd account update-password"* ]]
  [[ $output == *"kubectl -n argocd delete secret argocd-initial-admin-secret"* ]]
  # the password is never printed anywhere
  [[ $output != *s3cretpw* ]]
  [[ $output == *"3. Argo CD"* ]]
}

@test "no warning once it is gone" {
  STUB_ARGOCD_PW= run strict summary
  [ "$status" -eq 0 ]
  [[ $output != *"WARNING"* ]]
  [[ $output == *"already changed"* ]]
  [[ $output != *"3. Argo CD"* ]]
}
