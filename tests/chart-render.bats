#!/usr/bin/env bats
# Home Assistant pieces of the chart, rendered with helm template.
# Run from the repo root:  bats tests

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  CHART="$REPO/charts/rv-home-assistant"
  # The broker's pinned tag, read from values.yaml so a Renovate bump doesn't need a test edit.
  MOSQ_TAG="$(awk '$1 == "tag:" {gsub(/"/, "", $2); print $2; exit}' "$CHART/charts/mosquitto/values.yaml")"
  [ -n "$MOSQ_TAG" ]
}

render() { helm template rv "$CHART" --namespace rv-lab "$@"; }

@test "IngressRoute ha: host, websecure, service port 8123, release namespace" {
  out="$(render --show-only templates/ingressroute.yaml)"
  [[ "$out" == *"kind: IngressRoute"* ]]
  [[ "$out" == *"apiVersion: traefik.io/v1alpha1"* ]]
  [[ "$out" == *'Host(`ha.rv.buzzuti.com`)'* ]]
  [[ "$out" == *"- websecure"* ]]
  [[ "$out" == *"namespace: rv-lab"* ]]
  [[ "$out" == *"name: rv-rv-home-assistant-home-assistant"* ]]
  [[ "$out" == *"port: 8123"* ]]
  [[ "$out" != *"tls:"* ]]
}

@test "IngressRoute points at the Service that exists" {
  svc="$(render --show-only templates/home-assistant.yaml | awk '/^kind: Service$/{s=1} s&&/^  name:/{print $2; exit}')"
  [ -n "$svc" ]
  [[ "$(render --show-only templates/ingressroute.yaml)" == *"name: $svc"* ]]
}

@test "init container uses the HA image and mounts /config" {
  out="$(render --show-only templates/home-assistant.yaml)"
  img="$(echo "$out" | awk '/^      containers:/{c=1} c&&/image:/{print $2; exit}')"
  init="$(echo "$out" | awk '/initContainers:/{i=1} /^      containers:/{i=0} i')"
  [ -n "$init" ]
  [[ "$init" == *"image: $img"* ]]
  [[ "$init" == *"mountPath: /config"* ]]
  # fail open: a script failure must never keep Home Assistant from starting
  [[ "$init" == *'sh /scripts/remove-proxy-block.sh /config/configuration.yaml ||'* ]]
  [[ "$init" == *"Home Assistant starts anyway"* ]]
  [[ "$init" != *"TRUSTED_PROXIES"* ]]
}

@test "ConfigMap carries the script" {
  out="$(render --show-only templates/home-assistant.yaml)"
  [[ "$out" == *"remove-proxy-block.sh: |"* ]]
  [[ "$out" != *"ensure-proxy-config.sh"* ]]
  [[ "$out" == *"BEGIN rv-home-assistant chart"* ]]
}

@test "ingress.enabled=false renders no IngressRoute; the cleanup still runs" {
  run render --set homeAssistant.ingress.enabled=false --show-only templates/ingressroute.yaml
  [ "$status" -ne 0 ] || [[ "$output" != *"IngressRoute"* ]]
  out="$(render --set homeAssistant.ingress.enabled=false)"
  [[ "$out" != *"kind: IngressRoute"* ]]
  ha="$(render --set homeAssistant.ingress.enabled=false --show-only templates/home-assistant.yaml)"
  [[ "$ha" == *"kind: Deployment"* ]]
  [[ "$ha" == *"remove-proxy-block"* ]]
}

@test "the host is a value" {
  out="$(render --set homeAssistant.ingress.host=x.example.org)"
  [[ "$out" == *'Host(`x.example.org`)'* ]]
}

# --- MQTT logins (Secret rv-mqtt, made on the node by scripts/set-mqtt-passwords.sh) ---

MQTT_PODS=(charts/mosquitto/templates/deployment.yaml templates/librecoach-bridge.yaml templates/librecoach-nodered.yaml)

# Sections of a rendered Deployment: init containers, main containers, pod volumes.
init_of() { awk '/^      initContainers:/{s="i"} /^      containers:/{s="c"} /^      volumes:/{s="v"} s=="i"'; }
main_of() { awk '/^      initContainers:/{s="i"} /^      containers:/{s="c"} /^      volumes:/{s="v"} s=="c"'; }
vols_of() { awk '/^      initContainers:/{s="i"} /^      containers:/{s="c"} /^      volumes:/{s="v"} s=="v"'; }

@test "mosquitto config has password_file when auth is on" {
  out="$(render --show-only charts/mosquitto/templates/configmap.yaml)"
  [[ "$out" == *"password_file /mosquitto/auth/passwd"* ]]
  off="$(render --set mosquitto.auth.enabled=false --show-only charts/mosquitto/templates/configmap.yaml)"
  [[ "$off" != *"password_file"* ]]
}

@test "anonymous stays as allowAnonymous says" {
  # off by default once every client logs in
  out="$(render --show-only charts/mosquitto/templates/configmap.yaml)"
  [[ "$out" == *"allow_anonymous false"* ]]
  [[ "$out" == *"password_file /mosquitto/auth/passwd"* ]]
  on="$(render --set mosquitto.allowAnonymous=true --show-only charts/mosquitto/templates/configmap.yaml)"
  [[ "$on" == *"allow_anonymous true"* ]]
}

@test "the rv-mqtt Secret is mounted only in init containers" {
  # exactly the three pods that need it reference the Secret
  [ "$(render | grep -c 'secretName: rv-mqtt')" -eq 3 ]
  for t in "${MQTT_PODS[@]}"; do
    out="$(render --show-only "$t")"
    [[ "$(vols_of <<<"$out")" == *"secretName: rv-mqtt"* ]]
    [[ "$(init_of <<<"$out")" == *"mountPath: /run/rv-mqtt"* ]]
    [[ "$(main_of <<<"$out")" != *"rv-mqtt"* ]]
  done
}

@test "no mqtt_pass value in values.yaml and no One23four anywhere in the chart" {
  if grep -q 'mqtt_pass' "$CHART/values.yaml"; then false; fi
  if grep -rq 'One23four' "$CHART" "$REPO/gitops"; then false; fi
  if render | grep -q 'One23four'; then false; fi
  [[ "$(grep 'mqtt_user' "$CHART/values.yaml")" == *"mqtt_user: librecoach"* ]]
}

@test "setting librecoach.options.mqtt_pass fails the render" {
  run render --set librecoach.options.mqtt_pass=x
  [ "$status" -ne 0 ]
  [[ "$output" == *"rv-mqtt"* ]]
}

@test "librecoach options.json carries the placeholder, not a password" {
  out="$(render --show-only templates/librecoach-shim.yaml)"
  [[ "$out" == *'"mqtt_pass": "@MQTT_PASS@"'* ]]
  [[ "$out" == *'"mqtt_user": "librecoach"'* ]]
}

@test "init containers fail with \"run scripts/set-mqtt-passwords.sh\" when rv-mqtt is missing" {
  for t in "${MQTT_PODS[@]}"; do
    out="$(render --show-only "$t")"
    [[ "$(init_of <<<"$out")" == *"run scripts/set-mqtt-passwords.sh"* ]]
    [[ "$(init_of <<<"$out")" == *"exit 1"* ]]
    # the Secret volume is required: no pod starts without it
    if vols_of <<<"$out" | grep -A3 'secretName: rv-mqtt' | grep -q 'optional'; then false; fi
  done
}

@test "Mosquitto's init container hashes both logins into a file only the broker can read" {
  out="$(render --show-only charts/mosquitto/templates/deployment.yaml)"
  init="$(init_of <<<"$out")"
  [[ "$init" == *"image: \"eclipse-mosquitto:${MOSQ_TAG}\""* ]]
  [[ "$init" == *"homeassistant librecoach"* ]]
  [[ "$init" == *'/run/rv-mqtt/$u-password'* ]]
  [[ "$init" == *"mosquitto_passwd -U"* ]]
  [[ "$init" == *'chmod 0600 "$f"'* ]]
  # mosquitto_passwd -U needs a writable /tmp; the root filesystem is read-only
  [[ "$init" == *"readOnlyRootFilesystem: true"* ]]
  [[ "$(grep -B1 'mountPath: /tmp' <<<"$init")" == *"name: auth-tmp"* ]]
  [[ "$init" == *"mountPath: /mosquitto/auth"* ]]
  main="$(main_of <<<"$out")"
  [[ "$(grep -A2 'name: auth' <<<"$main")" == *"mountPath: /mosquitto/auth"* ]]
  [[ "$(grep -A2 'name: auth' <<<"$main")" == *"readOnly: true"* ]]
  [[ "$(vols_of <<<"$out")" == *"medium: Memory"* ]]
  off="$(render --set mosquitto.auth.enabled=false --show-only charts/mosquitto/templates/deployment.yaml)"
  [[ "$off" != *"rv-mqtt"* ]]
  [[ "$off" != *"initContainers"* ]]
}

@test "LibreCoach pods read options.json written by the mqtt-login init container" {
  for t in templates/librecoach-bridge.yaml templates/librecoach-nodered.yaml; do
    out="$(render --show-only "$t")"
    init="$(init_of <<<"$out")"
    [[ "$init" == *"name: mqtt-login"* ]]
    # same image as the broker (rvha.mosquittoImage), so it moves with the subchart's tag
    [[ "$init" == *"image: \"eclipse-mosquitto:${MOSQ_TAG}\""* ]]
    [[ "$init" == *"/run/rv-mqtt/librecoach-password"* ]]
    [[ "$init" == *"@MQTT_PASS@"* ]]
    # the password goes to sed in a script file, never on a command line
    [[ "$init" == *"sed -f"* ]]
    main="$(main_of <<<"$out")"
    [[ "$(grep -B1 -A2 'mountPath: /data/options.json' <<<"$main")" == *"name: mqtt-login"* ]]
    [[ "$(vols_of <<<"$out")" == *"name: mqtt-login"*"medium: Memory"* ]]
  done
}

@test "the mqtt-login init container drops every capability and cannot escalate" {
  for t in templates/librecoach-bridge.yaml templates/librecoach-nodered.yaml; do
    out="$(render --show-only "$t")"
    init="$(init_of <<<"$out" | awk '/^        - name: mqtt-login$/{s=1;print;next} s&&/^        - name: /{exit} s')"
    [ -n "$init" ]
    [[ "$init" == *"allowPrivilegeEscalation: false"* ]]
    [[ "$init" == *"capabilities:"*"drop:"*"ALL"* ]]
    [[ "$init" != *"add:"* ]]
  done
  # the files it reads stay world-readable, so uid 0 needs no DAC_OVERRIDE
  [[ "$(render --show-only templates/librecoach-bridge.yaml)" == *"defaultMode: 0444"* ]]
}

@test "Node-RED takes its MQTT login from options.json, and publish-config logs in" {
  out="$(render --show-only templates/librecoach-nodered.yaml)"
  init="$(init_of <<<"$out")"
  # LibreCoach's settings.js hard-codes the old password; the chart's lines after it win
  [[ "$init" == *'>> /config/settings.js'* ]]
  [[ "$init" == *'process.env.MQTT_PASS = o.mqtt_pass'* ]]
  [[ "$init" == *'XDG_CONFIG_HOME'* ]]
  # mqtt-login runs before publish-config
  names="$(grep -E '^        - name: ' <<<"$init" | awk '{print $3}' | tr '\n' ' ')"
  [[ "$names" == *"mqtt-login "*"publish-config "* ]]
  [[ "$names" == "librecoach-flows "* ]]
}

@test "MQTT clients in CI, NOTES and bootstrap log in through an options file on stdin" {
  # every client call except CI's anonymous-refusal check reads its login from /dev/stdin
  wf="$REPO/.github/workflows/test-stack.yaml"
  [ "$(grep -E 'mosquitto_(sub|pub) ' "$wf" | grep -vc -- '-o /dev/stdin')" -eq 1 ]
  grep -E 'mosquitto_sub ' "$wf" | grep -v -- '-o /dev/stdin' | grep -q -- "-t '#' -C 1 -W 5 2>&1"
  grep -q 'scripts/set-mqtt-passwords.sh' "$wf"
  grep -q 'add-mask' "$wf"
  notes="$(helm install --dry-run=client rv "$CHART" -n rv-lab)"
  notes="${notes#*NOTES:}"
  [ "$(grep -cE 'mosquitto_sub ' <<<"$notes")" -eq 2 ]
  [ "$(grep -E 'mosquitto_sub ' <<<"$notes" | grep -vc -- '-o /dev/stdin')" -eq 0 ]
  [ "$(grep -E 'mosquitto_sub ' "$REPO/bootstrap.sh" | grep -vc -- '-o /dev/stdin')" -eq 0 ]
  # no -P <password> on any command line
  if grep -qE 'mosquitto_(sub|pub) .*-P ' "$wf" "$REPO/bootstrap.sh"; then false; fi
  if grep -qE 'mosquitto_(sub|pub) .*-P ' <<<"$notes"; then false; fi
}

# --- NetworkPolicies (defence in depth; the Mosquitto login is the control) ---

netpol() { render --show-only templates/networkpolicies.yaml "$@"; }
# the policy document called $1
netpol_doc() { echo "$2" | awk -v n="$1" 'BEGIN{RS="---\n"} $0 ~ "name: "n"\n"'; }

@test "networkpolicies: mosquitto-ingress allows the mqtt port only from HA, node-red, shim, node, cni0" {
  doc="$(netpol_doc rv-rv-home-assistant-mosquitto-ingress "$(netpol)")"
  [ -n "$doc" ]
  [[ "$doc" == *"kind: NetworkPolicy"* ]]
  [[ "$doc" == *"namespace: rv-lab"* ]]
  [[ "$doc" == *"app.kubernetes.io/name: mosquitto"* ]]
  [[ "$doc" == *"policyTypes:"*"- Ingress"* ]]
  [[ "$doc" != *"- Egress"* ]]
  [[ "$doc" == *"port: mqtt"* ]]
  [[ "$doc" == *"protocol: TCP"* ]]
  [ "$(echo "$doc" | sed -n '/^  ingress:/,$p' | grep -c 'app.kubernetes.io/component:')" -eq 3 ]
  for c in home-assistant node-red supervisor-shim; do
    [[ "$doc" == *"app.kubernetes.io/component: $c"* ]]
  done
  [[ "$doc" == *"cidr: 192.168.50.87/32"* ]]
  [[ "$doc" == *"cidr: 10.42.0.1/32"* ]]
  [ "$(echo "$doc" | grep -c 'cidr:')" -eq 2 ]
  [[ "$doc" != *"10.42.0.0/16"* ]]
}

@test "networkpolicies: home-assistant-ingress allows 8123 only from Traefik, ServiceLB, LibreCoach, node, cni0, LAN" {
  doc="$(netpol_doc rv-rv-home-assistant-home-assistant-ingress "$(netpol)")"
  [ -n "$doc" ]
  [[ "$doc" == *"namespace: rv-lab"* ]]
  [[ "$doc" == *"app.kubernetes.io/component: home-assistant"* ]]
  [[ "$doc" == *"policyTypes:"*"- Ingress"* ]]
  [[ "$doc" != *"- Egress"* ]]
  [[ "$doc" == *"port: http"* ]]
  [[ "$doc" == *"kubernetes.io/metadata.name: kube-system"* ]]
  [[ "$doc" == *"app.kubernetes.io/name: traefik"* ]]
  [[ "$doc" == *"key: svccontroller.k3s.cattle.io/svcname"* ]]
  [[ "$doc" == *"operator: Exists"* ]]
  [[ "$doc" == *"app.kubernetes.io/component: node-red"* ]]
  [[ "$doc" == *"app.kubernetes.io/component: supervisor-shim"* ]]
  [[ "$doc" == *"cidr: 192.168.50.87/32"* ]]
  [[ "$doc" == *"cidr: 10.42.0.1/32"* ]]
  [[ "$doc" == *"cidr: 192.168.50.0/24"* ]]
  [[ "$doc" != *"10.42.0.0/16"* ]]
}

@test "networkpolicies: Home Assistant's policy admits the pod's port, whatever the Service port is" {
  # A NetworkPolicy port is the pod's port (the container's "http", 8123), never the Service's.
  doc="$(netpol_doc rv-rv-home-assistant-home-assistant-ingress "$(netpol --set homeAssistant.service.port=80)")"
  [ -n "$doc" ]
  [[ "$doc" == *"port: http"* ]]
  [[ "$doc" != *"port: 80"$'\n'* ]]
}

@test "networkpolicies: the LAN subnet reaches Home Assistant, not Mosquitto" {
  out="$(netpol --set lanCidr=10.9.8.0/24)"
  [[ "$(netpol_doc rv-rv-home-assistant-home-assistant-ingress "$out")" == *"cidr: 10.9.8.0/24"* ]]
  [[ "$(netpol_doc rv-rv-home-assistant-mosquitto-ingress "$out")" != *"10.9.8.0/24"* ]]
}

@test "networkpolicies: render fails without lanCidr" {
  run netpol --set lanCidr=
  [ "$status" -ne 0 ]
  [[ "$output" == *"lanCidr is required"* ]]
}

@test "networkpolicies: both are NetworkPolicy objects, count is exactly two" {
  [ "$(netpol | grep -c '^kind: NetworkPolicy')" -eq 2 ]
}

@test "networkpolicies: the mqtt port name matches Mosquitto's container port, whatever its number" {
  out="$(render --set mosquitto.service.port=1884)"
  doc="$(netpol_doc rv-rv-home-assistant-mosquitto-ingress "$out")"
  [[ "$doc" == *"port: mqtt"* ]]
  [[ "$doc" != *"1883"* ]]
  dep="$(render --set mosquitto.service.port=1884 --show-only charts/mosquitto/templates/deployment.yaml)"
  grep -A1 -- '- name: mqtt' <<<"$dep" | grep -q 'containerPort: 1884'
}

@test "networkpolicies: nodeAddress and cniAddress are values, admitted as /32" {
  out="$(netpol --set nodeAddress=192.168.50.9 --set cniAddress=10.42.1.1)"
  [[ "$out" == *"cidr: 192.168.50.9/32"* ]]
  [[ "$out" == *"cidr: 10.42.1.1/32"* ]]
  [[ "$out" != *"192.168.50.87/32"* ]]
}

@test "networkpolicies: enabled=false renders none" {
  out="$(render --set networkPolicy.enabled=false)"
  [[ "$out" != *"kind: NetworkPolicy"* ]]
}

@test "networkpolicies: on by default" {
  [[ "$(render)" == *"kind: NetworkPolicy"* ]]
}

@test "networkpolicies: librecoach disabled drops the LibreCoach selectors" {
  out="$(render --set librecoach.enabled=false --show-only templates/networkpolicies.yaml)"
  [[ "$out" != *"node-red"* ]]
  [[ "$out" != *"supervisor-shim"* ]]
}

@test "HA LoadBalancer sets allocateLoadBalancerNodePorts: false" {
  out="$(render --show-only templates/home-assistant.yaml)"
  [[ "$out" == *"allocateLoadBalancerNodePorts: false"* ]]
}

@test "HA LoadBalancer has lanCidr as its source range" {
  out="$(render --set lanCidr=10.9.8.0/24 --show-only templates/home-assistant.yaml)"
  [[ "$out" == *"loadBalancerSourceRanges:"* ]]
  [[ "$out" == *"- \"10.9.8.0/24\""* ]]
  [[ "$(render --show-only templates/home-assistant.yaml)" == *"- \"192.168.50.0/24\""* ]]
}

@test "HA LoadBalancer also admits cniAddress (the node's localhost traffic via cni0)" {
  out="$(render --show-only templates/home-assistant.yaml)"
  ranges="$(awk '/loadBalancerSourceRanges:/{s=1;next} s&&/^ *#/{next} s&&/^    - /{print;next} s{exit}' <<<"$out")"
  [ "$(grep -c . <<<"$ranges")" -eq 2 ]
  grep -qx '    - "192.168.50.0/24"' <<<"$ranges"
  grep -qx '    - "10.42.0.1/32"' <<<"$ranges"
  out="$(render --set cniAddress=10.42.1.1 --show-only templates/home-assistant.yaml)"
  [[ "$out" == *"- \"10.42.1.1/32\""* ]]
  [[ "$out" != *"10.42.0.1/32"* ]]
}

@test "render fails without nodeAddress or cniAddress, naming the value" {
  for v in nodeAddress cniAddress; do
    run render --set "$v="
    [ "$status" -ne 0 ]
    [[ "$output" == *"$v is required"* ]]
  done
}

@test "no value is written twice: the old address names and podCidr are gone" {
  for old in nodeLocalCidr nodeCidr cniCidr podCidr; do
    if grep -q "^ *$old:" "$CHART/values.yaml"; then echo "values.yaml still has $old"; false; fi
  done
}

@test "render fails without lanCidr" {
  run render --set lanCidr=null
  [ "$status" -ne 0 ]
  [[ "$output" == *lanCidr* ]]
}

@test "argocd-install's server source ranges are the chart's lanCidr and cniAddress (the one copy not read from values)" {
  # K3s applies argocd-install.yaml itself, so it cannot read the chart values; this keeps the two in step.
  f="$REPO/gitops/argocd/argocd-install.yaml"
  lan="$(awk '$1 == "lanCidr:" {print $2}' "$CHART/values.yaml")"
  cni="$(awk '$1 == "cniAddress:" {print $2}' "$CHART/values.yaml")"
  [ -n "$lan" ] && [ -n "$cni" ]
  ranges="$(awk '/^    server:/{s=1} s && /loadBalancerSourceRanges:/{r=1; next} r && /^ *- /{print $2; next} r {exit}' "$f")"
  [ "$ranges" = "$(printf '%s\n%s/32' "$lan" "$cni")" ]
}

@test "one Mosquitto version: the tag is written once, and the MQTT client containers use the broker's image" {
  [ "$(cat "$CHART/values.yaml" "$CHART/charts/mosquitto/values.yaml" | grep -cF "$MOSQ_TAG")" -eq 1 ]
  out="$(render --set mosquitto.image.tag=9.9.9-alpine)"
  [ "$(grep -c 'image: "*eclipse-mosquitto:' <<<"$out")" -ge 3 ]
  if grep 'image: "*eclipse-mosquitto:' <<<"$out" | grep -v '9.9.9-alpine'; then false; fi
}

@test "scripts in files/ reach their init containers whole, without the #! line or header comments" {
  out="$(render --show-only templates/librecoach-nodered.yaml)"
  for f in librecoach-flows npm-install; do
    body="$(sed '1d; /^#/d' "$CHART/files/$f.sh" | head -1)"
    last="$(tail -1 "$CHART/files/$f.sh")"
    [ -n "$body" ] && [ -n "$last" ]
    [[ "$out" == *"- |"$'\n'"              $body"* ]] || { echo "$f: args do not start with: $body"; false; }
    [[ "$out" == *"              $last"* ]] || { echo "$f: args lack its last line"; false; }
  done
  [[ "$out" != *'#!/bin/'* ]]
  [[ "$out" != *'shellcheck disable'* ]]
}

@test "LibreCoach without the mosquitto subchart fails the render, saying why" {
  run render --set mosquitto.enabled=false
  [ "$status" -ne 0 ]
  [[ "$output" == *"mosquitto.enabled"* ]]
  run render --set mosquitto.enabled=false --set librecoach.enabled=false
  [ "$status" -eq 0 ]
}

@test "a script path in files/ that does not exist fails the render" {
  tmp="$BATS_TEST_TMPDIR/chart"; cp -r "$CHART" "$tmp"
  sed -i 's|files/npm-install.sh|files/npm-instal.sh|' "$tmp/templates/librecoach-nodered.yaml"
  run helm template rv "$tmp" -n rv-lab
  [ "$status" -ne 0 ]
  [[ "$output" == *"files/npm-instal.sh"* ]]
}
