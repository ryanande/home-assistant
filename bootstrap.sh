#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# bootstrap.sh - fresh install of the RV-C Home Assistant lab on a new mini PC.
#
# Run on a freshly installed Ubuntu Server 24.04 or 26.04 LTS, from a clone of this repo:
#   git clone https://github.com/ryanande/home-assistant.git
#   cd home-assistant && sudo ./bootstrap.sh
#
# What it does, in order:
#   1. preflight checks (root, x86_64, Ubuntu 24.04 or 26.04, internet)
#   2. base packages, host timezone, inotify limits
#   3. grows the LVM root volume into the unused disk (Ubuntu only uses 100 GiB)
#   4. if ufw is active: SSH, 8123 and 8443 from the LAN only (LAN_CIDR, else the wired subnet; none: unchanged)
#   5. installs K3s and gives your login user kubectl access
#   6. installs Argo CD and applies the root app, which deploys everything else
#   7. waits for Home Assistant and prints URLs, the Argo CD password and status
#
# CAN (can0) is not set up here: notlost-libre's node-provisioning/setup_node.sh
# owns it on the node (udev rule + can-up@can0, and K3s waits for the link).
#
# Safe to re-run: every step checks before it changes anything.
#
# Settings (environment variables, e.g. `sudo HOST_TIMEZONE=America/Denver ./bootstrap.sh`):
#   HOST_TIMEZONE  host clock timezone                 (default America/Chicago)
#   K3S_CHANNEL    K3s release channel                 (default stable)
#   K3S_VERSION    exact K3s version (unset: the pin below; set but empty: latest on K3S_CHANNEL)
#   EXTEND_ROOT    grow the root volume: yes|no        (default yes)
#   LAN_CIDR       LAN subnet the firewall opens SSH/8123/8443 to  (default: the wired interface's subnet, never Wi-Fi)
#   WAIT_TIMEOUT   seconds allowed per wait step       (default 900)
#   GITOPS_REVISION  git branch/tag Argo CD deploys    (default main). Anything
#                  else skips the root app and applies gitops/argocd/apps/*.yaml
#                  pinned to that revision - used by CI to test a branch.
#   OFFLINE_BUNDLE   path to an offline rebuild bundle (notlost-libre's
#                  node-backup). Rebuilds with no internet: K3s via its air-gap
#                  path, Argo CD from the bundled chart, and the apps installed
#                  directly with Helm (same values as the Argo CD Application).
#
# Back online after an offline rebuild, hand the apps to Argo CD (once):
#   sudo ./bootstrap.sh --adopt
# -----------------------------------------------------------------------------
set -Eeuo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

HOST_TIMEZONE="${HOST_TIMEZONE:-America/Chicago}"
K3S_CHANNEL="${K3S_CHANNEL:-stable}"
# renovate: datasource=github-releases depName=k3s-io/k3s versioning=regex:^v(?<major>\d+)\.(?<minor>\d+)\.(?<patch>\d+)\+k3s(?<build>\d+)$
K3S_VERSION="${K3S_VERSION-v1.37.3+k3s1}"
EXTEND_ROOT="${EXTEND_ROOT:-yes}"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-900}"
GITOPS_REVISION="${GITOPS_REVISION:-main}"
OFFLINE_BUNDLE="${OFFLINE_BUNDLE:-}"
# Filesystem prefix for the tests (tests/bootstrap-offline.bats); empty on a real node.
ROOT="${ROOT:-}"

MANIFESTS=$ROOT/var/lib/rancher/k3s/server/manifests
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
export PATH="/usr/local/bin:$PATH"

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33m    WARNING: %s\033[0m\n' "$*" >&2; }
die()  { printf '\n\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }
trap 'die "failed at line $LINENO: $BASH_COMMAND (safe to fix and re-run)"' ERR

# wait_for <description> <command...>: retry every 5s until it succeeds.
wait_for() {
  local desc=$1; shift
  local deadline=$((SECONDS + WAIT_TIMEOUT))
  info "waiting for $desc ..."
  until "$@" >/dev/null 2>&1; do
    (( SECONDS < deadline )) || die "timed out after ${WAIT_TIMEOUT}s waiting for $desc"
    sleep 5
  done
}

app_synced() {
  [[ $(kubectl -n argocd get application "$1" -o jsonpath='{.status.sync.status}') == Synced ]]
}

# bundle_value <KEY>: a KEY=value setting from the offline bundle's MANIFEST.
bundle_value() {
  awk -v k="$1" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }' "$OFFLINE_BUNDLE/MANIFEST"
}

# argocd_chart: path of the bundle's one Argo CD chart (charts/argo-cd-<version>.tgz).
argocd_chart() {
  local charts=("$OFFLINE_BUNDLE"/charts/argo-cd-*.tgz)
  [[ ${#charts[@]} -eq 1 && -f ${charts[0]} ]] \
    || die "expected exactly one charts/argo-cd-*.tgz in the offline bundle"
  printf '%s\n' "${charts[0]}"
}

preflight() {
  log "Preflight checks"
  [[ $EUID -eq 0 ]] || die "run with sudo: sudo ./bootstrap.sh"
  [[ $(uname -m) == x86_64 ]] || die "expected an x86_64 host, found $(uname -m)"
  # shellcheck source=/dev/null
  . /etc/os-release
  if [[ ${ID:-} != ubuntu || ( ${VERSION_ID:-} != 24.04 && ${VERSION_ID:-} != 26.04 ) ]]; then
    warn "built for Ubuntu 24.04 and 26.04, found ${PRETTY_NAME:-unknown}; continuing"
  fi
  local f
  for f in gitops/argocd/argocd-install.yaml gitops/argocd/root-app.yaml; do
    [[ -f $REPO_DIR/$f ]] || die "missing $f - run this from a clone of the repo"
  done
  if [[ -n $OFFLINE_BUNDLE ]]; then
    [[ -f $OFFLINE_BUNDLE/MANIFEST ]] || die "offline bundle $OFFLINE_BUNDLE is missing MANIFEST"
    local chart want
    chart="$(argocd_chart)"
    # Everything used from the bundle runs as root or lands in the cluster, so check it against the
    # sha256 node-backup recorded (PART=<path> <sha256>) before using any of it.
    for f in k3s/k3s k3s/install.sh k3s/k3s-airgap-images-amd64.tar.zst images/cluster.tar \
             bin/helm deps/node-red-modules.tgz "charts/${chart##*/}"; do
      [[ -f $OFFLINE_BUNDLE/$f ]] || die "offline bundle $OFFLINE_BUNDLE is missing $f"
      want="$(awk -v p="PART=$f" '$1 == p {print $2; exit}' "$OFFLINE_BUNDLE/MANIFEST")"
      [[ -n $want ]] || die "offline bundle MANIFEST has no checksum for $f"
      [[ $(sha256sum "$OFFLINE_BUNDLE/$f" | cut -d' ' -f1) == "$want" ]] \
        || die "offline bundle $f does not match its MANIFEST checksum (corrupt or modified)"
    done
    info "offline mode: using the bundle at $OFFLINE_BUNDLE (no internet needed)"
  else
    curl -fsS --max-time 15 -o /dev/null https://get.k3s.io \
      || die "no internet access (https://get.k3s.io unreachable)"
  fi
  info "$(nproc) CPU threads, $(awk '/MemTotal/{printf "%.0f", $2/1048576}' /proc/meminfo) GiB RAM"
}

base_system() {
  log "Base packages and host settings"
  export DEBIAN_FRONTEND=noninteractive
  # Offline, apt already points at the bundle's local repo (rebuild.sh did the update).
  [[ -n $OFFLINE_BUNDLE ]] || apt-get update -qq
  apt-get install -y -qq curl git jq >/dev/null
  timedatectl set-timezone "$HOST_TIMEZONE"
  info "timezone: $HOST_TIMEZONE"
  # K3s, Argo CD and Home Assistant together exceed Ubuntu's default of 128
  # inotify instances, which shows up as "too many open files" in pod logs.
  cat > "$ROOT/etc/sysctl.d/90-rv-lab.conf" <<'EOF'
fs.inotify.max_user_instances = 1024
fs.inotify.max_user_watches = 524288
EOF
  sysctl -q --system
}

apparmor_mosquitto() {
  # Ubuntu 26.04's apparmor package ships a profile attached to
  # /usr/sbin/mosquitto. The eclipse-mosquitto image has its binary at the same
  # path, so the host profile confines the container and denies reads of
  # /mosquitto/config/mosquitto.conf; the broker then exits at startup.
  # Keep the profile and allow only the container's own paths.
  local profile=/etc/apparmor.d/mosquitto local_rules=/etc/apparmor.d/local/mosquitto
  [[ -f $profile ]] || return 0
  log "Allowing the mosquitto container's paths in its host AppArmor profile"
  mkdir -p "$(dirname "$local_rules")"
  cat > "$local_rules" <<'EOF2'
# Managed by bootstrap.sh: eclipse-mosquitto container paths.
/mosquitto/** r,
/mosquitto/data/** rwk,
/mosquitto/log/** rw,
EOF2
  if command -v apparmor_parser >/dev/null; then
    apparmor_parser -r "$profile"
  fi
}

extend_root() {
  [[ $EXTEND_ROOT == yes ]] || return 0
  local src vg free_g
  src=$(findmnt -no SOURCE /)
  if ! lvs "$src" >/dev/null 2>&1; then
    info "root filesystem is not on LVM; nothing to grow"
    return 0
  fi
  vg=$(lvs --noheadings -o vg_name "$src" | tr -d ' ')
  free_g=$(vgs --noheadings --units g --nosuffix -o vg_free "$vg" | tr -d ' ')
  free_g=${free_g%.*}
  if (( ${free_g:-0} >= 5 )); then
    log "Growing the root volume into ${free_g} GiB of unused disk"
    info "Ubuntu's installer caps / at 100 GiB; K3s volumes (HA config, database) live on /"
    lvextend -q -r -l +100%FREE "$src"
  fi
  info "/ is now $(df -h --output=size / | tail -1 | tr -d ' ')"
}

# True when A.B.C.D/P could be "the LAN": octets 0-255, a prefix from /8 to /30, and not
# link-local (169.254.0.0/16, what a NIC gets when DHCP fails). Anything else would narrow the
# ports to a subnet nobody is on, or open them to the world (/0).
lan_cidr_usable() {
  [[ $1 =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})/([0-9]{1,2})$ ]] || return 1
  local a=$((10#${BASH_REMATCH[1]})) b=$((10#${BASH_REMATCH[2]})) c=$((10#${BASH_REMATCH[3]}))
  local e=$((10#${BASH_REMATCH[4]})) len=$((10#${BASH_REMATCH[5]}))
  ((a <= 255 && b <= 255 && c <= 255 && e <= 255)) || return 1
  ((len >= 8 && len <= 30)) || return 1
  ((a == 169 && b == 254)) && return 1
  return 0
}

# The IPv4 subnet of the first WIRED interface (en*/eth*, not wireless, not virtual) that has a
# usable address (lan_cidr_usable): 192.168.50.87/24 -> 192.168.50.0/24. Never Wi-Fi (a
# campground uplink is not the LAN), never link-local. Prints nothing when there is none.
lan_cidr() {
  local d dev addr len a b c e ip mask n
  for d in "$ROOT"/sys/class/net/*; do
    dev=${d##*/}
    [[ $dev == en* || $dev == eth* ]] || continue
    [[ -e $d/wireless || -e $d/phy80211 ]] && continue
    addr=$(ip -4 -o addr show dev "$dev" 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="inet"){print $(i+1); exit}}')
    [[ -n $addr ]] || continue
    if ! lan_cidr_usable "$addr"; then
      warn "$dev has $addr, which is not a usable LAN subnet (link-local, or a prefix outside /8-/30); skipped"
      continue
    fi
    [[ $addr =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)\.([0-9]+)/([0-9]+)$ ]] || continue
    a=$((10#${BASH_REMATCH[1]})) b=$((10#${BASH_REMATCH[2]})) c=$((10#${BASH_REMATCH[3]})) e=$((10#${BASH_REMATCH[4]})) len=$((10#${BASH_REMATCH[5]}))
    ip=$(((a << 24) | (b << 16) | (c << 8) | e))
    mask=$(((0xFFFFFFFF << (32 - len)) & 0xFFFFFFFF))
    n=$((ip & mask))
    echo "$(((n >> 24) & 255)).$(((n >> 16) & 255)).$(((n >> 8) & 255)).$((n & 255))/$len"
    return 0
  done
}

# SSH, Home Assistant (8123) and Argo CD (8443) answer the LAN only. LAN_CIDR comes from the
# environment (notlost-libre passes it), else the wired interface's subnet. With neither: warn,
# add no app rules and delete nothing (never end with no SSH rule while ufw is active). An
# any-source rule is deleted only while `ufw status` lists the LAN rule for the same port.
firewall() {
  command -v ufw >/dev/null && grep -q '^Status: active' < <(ufw status) || return 0
  local lan=${LAN_CIDR:-} p name st ok=1
  [[ -n $lan ]] || lan=$(lan_cidr)
  if [[ -n $lan ]] && ! lan_cidr_usable "$lan"; then
    warn "LAN_CIDR=$lan is not a usable LAN subnet (link-local, or a prefix outside /8-/30); treating it as none"
    lan=
  fi
  if [[ -z $lan ]]; then
    warn "no wired IPv4 subnet (LAN_CIDR unset; no wired interface, link down, no address, or Wi-Fi only): ufw app rules left as they are. Once the LAN is up: sudo LAN_CIDR=<cidr> bash -c 'source bootstrap.sh && firewall'"
  else
    log "ufw is active - opening SSH, Home Assistant and Argo CD to $lan"
    for p in 22:SSH 8123:'Home Assistant' 8443:'Argo CD'; do
      ufw allow from "$lan" to any port "${p%%:*}" proto tcp comment "${p#*:}" >/dev/null \
        || { warn "ufw allow from $lan to port ${p%%:*} failed; any-source rules kept"; ok=0; }
    done
    if ((ok)); then
      # Only now, with the LAN rules listed, drop the any-source rules an earlier run added
      # (ufw deletes the IPv4 and IPv6 twins together).
      st=$(ufw status 2>/dev/null || true)
      for p in 22 8123 8443; do
        grep -qE "^$p/tcp +ALLOW +${lan//./\\.}( +#.*)? *\$" <<<"$st" \
          || { warn "ufw does not list $p/tcp from $lan; keeping $p/tcp from anywhere"; continue; }
        grep -qE "^$p/tcp( \(v6\))? +ALLOW +Anywhere" <<<"$st" || continue
        ufw delete allow "$p/tcp" >/dev/null </dev/null \
          || warn "could not delete the any-source $p/tcp rule; remove it by hand (ufw status numbered)"
      done
    fi
  fi
  ufw allow from 10.42.0.0/16 comment 'K3s pods' >/dev/null
  ufw allow from 10.43.0.0/16 comment 'K3s services' >/dev/null
}

install_k3s() {
  log "K3s"
  if systemctl is-active -q k3s; then
    info "already running: $(k3s --version | head -1)"
  elif [[ -n $OFFLINE_BUNDLE ]]; then
    install_k3s_airgap
  else
    # Download first (with retries and visible errors) rather than piping
    # curl into sh, so a network hiccup fails loudly instead of silently.
    local installer
    installer=$(mktemp)
    curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors -o "$installer" https://get.k3s.io \
      || die "could not download the K3s installer from https://get.k3s.io"
    # INSTALL_K3S_VERSION, when set, takes precedence over the channel.
    INSTALL_K3S_CHANNEL="$K3S_CHANNEL" INSTALL_K3S_VERSION="$K3S_VERSION" sh "$installer" server \
      || die "the K3s installer failed (exit $?); its output is above"
    rm -f "$installer"
  fi
  wait_for "the K3s API" kubectl get --raw /readyz
  wait_for "the node to be Ready" kubectl wait --for=condition=Ready node --all --timeout=5s

  # Let the login user run kubectl without sudo.
  if [[ -n ${SUDO_USER:-} && $SUDO_USER != root ]]; then
    local home group
    home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
    group=$(id -gn "$SUDO_USER")
    install -d -m 0700 -o "$SUDO_USER" -g "$group" "$home/.kube"
    install -m 0600 -o "$SUDO_USER" -g "$group" /etc/rancher/k3s/k3s.yaml "$home/.kube/config"
    # shellcheck disable=SC2016  # $HOME is meant to expand in the user's shell
    grep -qs 'KUBECONFIG=' "$home/.bashrc" \
      || echo 'export KUBECONFIG=$HOME/.kube/config' >> "$home/.bashrc"
    info "kubectl configured for $SUDO_USER (open a new shell to pick it up)"
  fi
}

# K3s's air-gap install: the bundle's binary and images, its install.sh with no
# download, pinned to the K3s version the bundle was taken from. K3s imports
# every image tarball in agent/images/ when it starts, so the cluster's own
# images (images/cluster.tar) go there too.
install_k3s_airgap() {
  local version images=$ROOT/var/lib/rancher/k3s/agent/images
  version=$(bundle_value K3S_VERSION)
  [[ -n $version ]] || die "the offline bundle's MANIFEST has no K3S_VERSION"
  info "air-gap install of K3s $version from the offline bundle"
  install -D -m 0755 "$OFFLINE_BUNDLE/k3s/k3s" "$ROOT/usr/local/bin/k3s"
  install -d -m 0755 "$images"
  install -m 0644 "$OFFLINE_BUNDLE/k3s/k3s-airgap-images-amd64.tar.zst" "$OFFLINE_BUNDLE/images/cluster.tar" "$images/"
  INSTALL_K3S_SKIP_DOWNLOAD=true INSTALL_K3S_VERSION="$version" sh "$OFFLINE_BUNDLE/k3s/install.sh" server \
    || die "the K3s air-gap installer failed (exit $?); its output is above"
}

# Writes the K3s HelmChart that installs Argo CD. Offline, the chart comes from
# the bundle via K3s's air-gap pattern: the .tgz goes in server/static/charts/
# and the HelmChart points at it on the K3s API (no repo:, no version:, and no
# Renovate comment for the version).
# (Not chartContent: K3s's deploy controller keeps the applied object in an
# annotation, and a ~200 KB chart would exceed the 256 KiB annotation limit.)
install_argocd_manifest_only() {
  local src=$REPO_DIR/gitops/argocd/argocd-install.yaml
  if [[ -z $OFFLINE_BUNDLE ]]; then
    install -D -m 0644 "$src" "$MANIFESTS/argocd.yaml"
    return 0
  fi
  local tgz name tmp line
  tgz=$(argocd_chart)
  name=$(basename "$tgz")
  install -D -m 0644 "$tgz" "$ROOT/var/lib/rancher/k3s/server/static/charts/$name"
  tmp=$(mktemp)
  while IFS= read -r line || [[ -n $line ]]; do
    case $line in
      '  repo:'* | '  version:'* | '  # renovate:'*) ;;
      '  chart:'*) printf '  chart: https://%%{KUBERNETES_API}%%/static/charts/%s\n' "$name" ;;
      *) printf '%s\n' "$line" ;;
    esac
  done < "$src" > "$tmp"
  grep -q '^  chart: https://%{KUBERNETES_API}%/' "$tmp" || die "no 'chart:' line to replace in $src"
  install -D -m 0644 "$tmp" "$MANIFESTS/argocd.yaml"
  rm -f "$tmp"
}

install_argocd() {
  log "Argo CD"
  # Another stack (or an earlier run) may already own Argo CD. Never rewrite or
  # upgrade it; just wait until it is healthy. Its NodePorts are closed either way
  # (argocd_close_nodeports): on this node a NodePort skips the LAN-only source ranges.
  if kubectl get crd applications.argoproj.io >/dev/null 2>&1; then
    info "Argo CD already installed (Application CRD exists); leaving it as is"
  else
    install_argocd_manifest_only
    wait_for "the Argo CD CRDs" \
      kubectl wait --for=condition=Established crd/applications.argoproj.io --timeout=5s
  fi
  # Also covers a re-run after an interrupted install (CRD up, deployments not yet).
  # A timeout here usually means Argo CD lives outside namespace "argocd".
  wait_for "the Argo CD deployments to be created in namespace argocd" \
    kubectl -n argocd get deploy/argocd-server
  kubectl -n argocd rollout status deploy/argocd-server --timeout="${WAIT_TIMEOUT}s"
  kubectl -n argocd rollout status deploy/argocd-repo-server --timeout="${WAIT_TIMEOUT}s"
  kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout="${WAIT_TIMEOUT}s"
  argocd_close_nodeports
}

# The argo-cd chart has no value for allocateLoadBalancerNodePorts, and NodePorts skip the Service's
# loadBalancerSourceRanges. Kubernetes keeps NodePorts already allocated when allocation turns off, so
# each is removed too, in the same patch (safe with externalTrafficPolicy: Cluster, the default).
# Runs every time; a Service with none left is not patched.
argocd_close_nodeports() {
  local lines i=0 ops='[{"op":"add","path":"/spec/allocateLoadBalancerNodePorts","value":false}' open=0 port
  if ! lines=$(kubectl -n argocd get svc argocd-server \
    -o jsonpath='{range .spec.ports[*]}{.nodePort}{"\n"}{end}'); then
    warn "could not read Service argocd/argocd-server to close its NodePorts; check: kubectl -n argocd get svc"
    return 0
  fi
  while IFS= read -r port; do
    if [[ -n $port ]]; then
      ops+=",{\"op\":\"remove\",\"path\":\"/spec/ports/$i/nodePort\"}"
      open=1
    fi
    i=$((i + 1))
  done <<<"$lines"
  ((open)) || return 0
  info "closing the argocd-server NodePorts (they skip loadBalancerSourceRanges)"
  kubectl -n argocd patch svc argocd-server --type json -p "$ops]" >/dev/null ||
    warn "could not remove the argocd-server NodePorts; run the README's one-time patch (Argo CD section)"
}

# Before the root app was renamed to rv-home-assistant-root it was called "root".
# Left in place, both would reconcile the same children, so retire the old one
# (orphaning, so the children keep running) - but only if it is this repo's.
retire_old_root() {
  local url
  url=$(kubectl -n argocd get application root -o jsonpath='{.spec.source.repoURL}' 2>/dev/null || true)
  [[ $url == *ryanande/home-assistant* ]] || return 0
  info "Removing the old 'root' Application (replaced by rv-home-assistant-root); children keep running"
  kubectl -n argocd delete application root --cascade=orphan
}

# Offline there is no GitHub for Argo CD to sync from, so install the chart
# straight from this clone with Helm, using the values the Argo CD Application
# carries. `bootstrap.sh --adopt` hands it to Argo CD once back online.
helm_install_offline() {
  local values
  install -D -m 0755 "$OFFLINE_BUNDLE/bin/helm" "$ROOT/usr/local/bin/helm"
  values=$(mktemp --suffix=.json)
  kubectl create --dry-run=client -o json -f "$REPO_DIR/gitops/argocd/apps/rv-home-assistant.yaml" \
    | jq -e .spec.source.helm.valuesObject > "$values"
  helm upgrade --install rv-home-assistant "$REPO_DIR/charts/rv-home-assistant" -n rv-lab --create-namespace \
    -f "$values"
  rm -f "$values"
}

pvc_bound() {
  [[ $(kubectl -n rv-lab get pvc "$1" -o jsonpath='{.status.phase}') == Bound ]]
}

# Node-RED's npm-install init container fails offline until its modules exist,
# so put the bundle's copy (taken from a working node's /config) into its
# volume, once, and recreate the pod so the init containers run again.
seed_node_red_modules() {
  local pvc=rv-home-assistant-node-red pv dir
  wait_for "the Node-RED volume to be bound" pvc_bound "$pvc"
  pv=$(kubectl -n rv-lab get pvc "$pvc" -o jsonpath='{.spec.volumeName}')
  dir=$(kubectl get pv "$pv" -o jsonpath='{.spec.hostPath.path}{.spec.local.path}')
  [[ -n $dir ]] || die "could not find the host directory of volume $pv (Node-RED's $pvc)"
  dir=$ROOT$dir
  # The same module the npm-install init container's offline fallback checks for;
  # a failed npm install can leave a partial node_modules without it.
  if [[ -d $dir/node_modules/node-red-contrib-home-assistant-websocket ]]; then
    info "Node-RED's npm modules already present in $dir"
    return 0
  fi
  info "seeding Node-RED's npm modules from the offline bundle into $dir"
  tar -xzf "$OFFLINE_BUNDLE/deps/node-red-modules.tgz" --numeric-owner -C "$dir"
  kubectl -n rv-lab delete pod -l app.kubernetes.io/instance=rv-home-assistant,app.kubernetes.io/component=node-red \
    --wait=false
}

# Mosquitto and LibreCoach's pods wait for Secret rv-mqtt (their MQTT logins).
# Make it before the apps start; the script keeps an existing Secret, so a
# rerun (or an offline rebuild of a node that already has it) changes nothing.
mqtt_logins() {
  kubectl create namespace rv-lab --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  "$REPO_DIR/scripts/set-mqtt-passwords.sh"
}

deploy_apps() {
  mqtt_logins
  if [[ -n $OFFLINE_BUNDLE ]]; then
    log "Deploying apps with Helm from this clone (offline bundle; Argo CD takes over after --adopt)"
    helm_install_offline
    seed_node_red_modules
  elif [[ $GITOPS_REVISION == main ]]; then
    log "Deploying apps from git (Argo CD root app)"
    kubectl apply -f "$REPO_DIR/gitops/argocd/root-app.yaml"
    retire_old_root
  else
    # The root app would re-sync the children back to main, so apply them
    # directly with targetRevision pointed at the branch under test.
    log "Deploying apps from git revision '$GITOPS_REVISION' (test mode, no root app)"
    local f
    for f in "$REPO_DIR"/gitops/argocd/apps/*.yaml; do
      sed "s|targetRevision: main|targetRevision: $GITOPS_REVISION|" "$f" | kubectl apply -f -
    done
  fi
  if [[ -z $OFFLINE_BUNDLE ]]; then
    wait_for "the rv-home-assistant Application" kubectl -n argocd get application/rv-home-assistant
    wait_for "rv-home-assistant to sync from GitHub" app_synced rv-home-assistant
  fi
  wait_for "the MQTT broker" \
    kubectl -n rv-lab rollout status deploy/rv-home-assistant-mosquitto --timeout=5s
  info "Home Assistant's first start pulls a ~1.5 GB image; this can take several minutes"
  wait_for "Home Assistant" \
    kubectl -n rv-lab rollout status deploy/rv-home-assistant-home-assistant --timeout=5s
  wait_for "LibreCoach Node-RED (installs flow dependencies on first start)" \
    kubectl -n rv-lab rollout status deploy/rv-home-assistant-node-red --timeout=5s
}

# --adopt: back online after an offline rebuild, apply the root app so Argo CD
# takes over the Helm-installed apps and syncs them from GitHub. Helm's release
# records are removed only once Argo CD reports the app Synced.
adopt() {
  log "Handing the Helm-installed apps to Argo CD"
  [[ -z $OFFLINE_BUNDLE ]] || die "--adopt needs the internet; run it without OFFLINE_BUNDLE"
  kubectl apply -f "$REPO_DIR/gitops/argocd/root-app.yaml"
  wait_for "the rv-home-assistant Application" kubectl -n argocd get application/rv-home-assistant
  wait_for "rv-home-assistant to sync from GitHub" app_synced rv-home-assistant
  info "Argo CD manages rv-home-assistant; removing the Helm release records left by the offline install"
  kubectl -n rv-lab delete secret -l owner=helm,name=rv-home-assistant
}

summary() {
  local ip initial_secret can bridge canstatus
  ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") print $(i + 1)}')
  # Existence only: the password is never read or printed here (see README, "Argo CD").
  initial_secret=$(kubectl -n argocd get secret argocd-initial-admin-secret -o name 2>/dev/null || true)
  can=$(ip -details link show can0 2>/dev/null | grep -oE 'state [A-Z-]+|bitrate [0-9]+' | tr '\n' ' ' || true)
  bridge=$(kubectl -n rv-lab get pods -l app.kubernetes.io/component=vehicle-bridge --no-headers \
            2>/dev/null | awk '{print $3 " (restarts: " $4 ")"}' || true)
  # Mosquitto refuses anonymous clients: log in as librecoach with an options
  # file on stdin, so the password is never on a command line.
  canstatus=$( { printf -- '-u librecoach\n-P %s\n' \
                   "$(kubectl -n rv-lab get secret rv-mqtt -o jsonpath='{.data.librecoach-password}' | base64 -d)"; } |
            kubectl -n rv-lab exec -i deploy/rv-home-assistant-mosquitto -- \
            mosquitto_sub -o /dev/stdin -t can/status -C 1 -W 5 2>/dev/null || true)

  log "Done"
  if [[ -n $initial_secret ]]; then
    warn "Argo CD's admin password is still the first-run one (Secret argocd-initial-admin-secret). Change it (Argo CD UI -> User Info -> Update Password, or: argocd account update-password), then delete the Secret: kubectl -n argocd delete secret argocd-initial-admin-secret"
  fi
  cat <<EOF

    Home Assistant   http://${ip:-<this-ip>}:8123     (create your owner account)
    Argo CD          https://${ip:-<this-ip>}:8443    (self-signed certificate)
                     user: admin   ${initial_secret:+password: first-run password, see README "Argo CD"}${initial_secret:-password: already changed}

    CAN can0         ${can:-not detected - plug in the SH-C31G; CAN is set up by notlost-libre setup_node.sh}
    vehicle_bridge   ${bridge:-not found}   can/status: ${canstatus:-<none yet>}

    Next steps
      1. Home Assistant: create your account, then Settings -> Devices & Services
         -> Add Integration -> MQTT
         broker: rv-home-assistant-mosquitto.rv-lab.svc.cluster.local   port: 1883
         user: homeassistant   password (read it on the node):
         kubectl -n rv-lab get secret rv-mqtt -o jsonpath='{.data.homeassistant-password}' | base64 -d
      2. LibreCoach: in Home Assistant, your profile -> Security -> Long-lived
         access tokens -> Create token, then:  ./scripts/set-ha-token.sh
${initial_secret:+      3. Argo CD: change the admin password (User Info), then
         kubectl -n argocd delete secret argocd-initial-admin-secret
}      4. Check raw RV-C traffic:  candump can0
EOF
}

main() {
  if [[ ${1:-} == -h || ${1:-} == --help ]]; then
    sed -n '3,/^# ---/{/^# ---/d;p}' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0
  fi
  if [[ ${1:-} == --adopt ]]; then
    [[ $EUID -eq 0 ]] || die "run with sudo: sudo ./bootstrap.sh --adopt"
    adopt
    exit 0
  fi
  preflight
  base_system
  apparmor_mosquitto
  extend_root
  firewall
  install_k3s
  install_argocd
  deploy_apps
  summary
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
