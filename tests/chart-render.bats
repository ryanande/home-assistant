#!/usr/bin/env bats
# Home Assistant pieces of the chart, rendered with helm template.
# Run from the repo root:  bats tests

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  CHART="$REPO/charts/rv-home-assistant"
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
  [[ "$init" == *"image: \"eclipse-mosquitto:2.1.2-alpine\""* ]]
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
    [[ "$init" == *'image: "eclipse-mosquitto:2.1.2-alpine"'* ]]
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
