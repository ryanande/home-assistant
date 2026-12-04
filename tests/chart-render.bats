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
  [[ "$init" == *"TRUSTED_PROXIES"* ]]
  # fail open: a script failure must never keep Home Assistant from starting
  [[ "$init" == *'sh /scripts/ensure-proxy-config.sh /config/configuration.yaml ||'* ]]
  [[ "$init" == *"Home Assistant starts without the proxy settings"* ]]
  [[ "$init" == *"10.42.0.0/16"* ]]
}

@test "ConfigMap carries the script" {
  out="$(render --show-only templates/home-assistant.yaml)"
  [[ "$out" == *"ensure-proxy-config.sh: |"* ]]
  [[ "$out" == *"BEGIN rv-home-assistant chart"* ]]
}

@test "ingress.enabled=false renders no IngressRoute and no init container" {
  run render --set homeAssistant.ingress.enabled=false --show-only templates/ingressroute.yaml
  [ "$status" -ne 0 ] || [[ "$output" != *"IngressRoute"* ]]
  out="$(render --set homeAssistant.ingress.enabled=false)"
  [[ "$out" != *"kind: IngressRoute"* ]]
  ha="$(render --set homeAssistant.ingress.enabled=false --show-only templates/home-assistant.yaml)"
  [[ "$ha" == *"kind: Deployment"* ]]
  [[ "$ha" != *"initContainers:"* ]]
}

@test "trustedProxies and host are values" {
  out="$(render --set 'homeAssistant.trustedProxies={10.0.0.0/8,172.16.0.0/12}' --set homeAssistant.ingress.host=x.example.org)"
  [[ "$out" == *'10.0.0.0/8 172.16.0.0/12'* ]]
  [[ "$out" == *'Host(`x.example.org`)'* ]]
}
