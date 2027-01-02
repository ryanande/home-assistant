{{/* Chart name, truncated to the 63-char DNS label limit. */}}
{{- define "rvha.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Fully qualified base name: <release> (or <release>-<chart> if they differ). */}}
{{- define "rvha.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else if contains (include "rvha.name" .) .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name (include "rvha.name" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/* Common labels. Pass a dict: (dict "ctx" $ "component" "x"). */}}
{{- define "rvha.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .ctx.Chart.Name .ctx.Chart.Version | replace "+" "_" }}
app.kubernetes.io/name: {{ include "rvha.name" .ctx }}
app.kubernetes.io/instance: {{ .ctx.Release.Name }}
app.kubernetes.io/component: {{ .component }}
app.kubernetes.io/version: {{ .ctx.Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .ctx.Release.Service }}
app.kubernetes.io/part-of: rv-home-assistant
{{- end -}}

{{/* Selector labels - must stay immutable across upgrades. */}}
{{- define "rvha.selectorLabels" -}}
app.kubernetes.io/name: {{ include "rvha.name" .ctx }}
app.kubernetes.io/instance: {{ .ctx.Release.Name }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{/* In-cluster MQTT host; must match the mosquitto subchart's Service name. */}}
{{- define "rvha.mqttHost" -}}
{{- printf "%s-mosquitto.%s.svc.cluster.local" .Release.Name .Release.Namespace -}}
{{- end -}}

{{/* LibreCoach image: vehicle_bridge and the Node-RED flows both come from it. */}}
{{- define "rvha.librecoachImage" -}}
{{- printf "ghcr.io/backroads4me/%s-librecoach:%s" .Values.librecoach.arch .Values.librecoach.version -}}
{{- end -}}

{{/* /data/options.json as the add-on would receive it, except mqtt_pass: a
     placeholder the mqtt-login init container replaces from Secret rv-mqtt. */}}
{{- define "rvha.librecoachOptions" -}}
{{- if hasKey .Values.librecoach.options "mqtt_pass" -}}
{{- fail (printf "librecoach.options.mqtt_pass must not be set: the password comes from Secret %s (scripts/set-mqtt-passwords.sh)" .Values.mosquitto.auth.secret) -}}
{{- end -}}
{{- $opts := deepCopy .Values.librecoach.options -}}
{{- $_ := set $opts "mqtt_pass" "@MQTT_PASS@" -}}
{{- $_ := set $opts "can_interface" .Values.canBus.interfaceName -}}
{{- $_ := set $opts "prevent_flow_updates" .Values.librecoach.nodeRed.preventFlowUpdates -}}
{{- toPrettyJson $opts -}}
{{- end -}}

{{/* SUPERVISOR_TOKEN from the HA token Secret; optional so pods start before it exists. */}}
{{- define "rvha.supervisorTokenEnv" -}}
- name: SUPERVISOR_TOKEN
  valueFrom:
    secretKeyRef:
      name: {{ .Values.librecoach.haTokenSecret }}
      key: token
      optional: true
{{- end -}}

{{/* LibreCoach's MQTT login. Pass a dict: (dict "ctx" $ "uid" <main container's uid>).
     The init container writes the final options.json (and, for mosquitto_pub, a
     client config file) into the in-memory mqtt-login volume; the Secret is
     mounted only here. The password reaches sed through a script file, never argv. */}}
{{- define "rvha.mqttLoginInit" -}}
{{- $ctx := .ctx -}}
{{- $secret := $ctx.Values.mosquitto.auth.secret -}}
{{- $key := printf "%s-password" $ctx.Values.librecoach.options.mqtt_user -}}
- name: mqtt-login
  image: {{ include "rvha.mosquittoImage" $ctx | quote }}
  imagePullPolicy: IfNotPresent
  command: ["/bin/sh", "-ec"]
  args:
    - |
      umask 077
      k=/run/rv-mqtt/{{ $key }}
      if [ ! -s "$k" ]; then
        echo "Secret {{ $secret }} has no key {{ $key }}: run scripts/set-mqtt-passwords.sh on the node" >&2
        exit 1
      fi
      pw=$(cat "$k")
      case "$pw" in
        *[!0-9a-f]*) echo "{{ $key }} in Secret {{ $secret }} is not hex: run scripts/set-mqtt-passwords.sh --rotate" >&2; exit 1 ;;
      esac
      out=/run/librecoach
      printf 's/@MQTT_PASS@/%s/\n' "$pw" > "$out/pass.sed"
      sed -f "$out/pass.sed" /run/librecoach-options/options.json > "$out/options.json"
      rm -f "$out/pass.sed"
      if grep -q '@MQTT_PASS@' "$out/options.json"; then
        echo "options.json still has the @MQTT_PASS@ placeholder" >&2; exit 1
      fi
      # mosquitto_pub/sub read default options from $XDG_CONFIG_HOME/mosquitto_pub.
      printf -- '-u %s\n-P %s\n' {{ $ctx.Values.librecoach.options.mqtt_user | quote }} "$pw" > "$out/mosquitto_pub"
      echo "MQTT login for {{ $ctx.Values.librecoach.options.mqtt_user }} written"
  # No capabilities, even as uid 0 (the bridge): the Secret (0444) and ConfigMap (0644) files are
  # world-readable and the emptyDir is 0777, so neither DAC_OVERRIDE nor CHOWN is needed.
  securityContext:
    runAsUser: {{ .uid }}
    runAsGroup: {{ .uid }}
    allowPrivilegeEscalation: false
    readOnlyRootFilesystem: true
    capabilities:
      drop: ["ALL"]
  volumeMounts:
    - name: rv-mqtt
      mountPath: /run/rv-mqtt
      readOnly: true
    - name: librecoach-options
      mountPath: /run/librecoach-options
      readOnly: true
    - name: mqtt-login
      mountPath: /run/librecoach
{{- end -}}

{{/* Pod volumes for rvha.mqttLoginInit. */}}
{{- define "rvha.mqttLoginVolumes" -}}
# options.json with the password, in memory only.
- name: mqtt-login
  emptyDir:
    medium: Memory
    sizeLimit: 1Mi
- name: librecoach-options
  configMap:
    name: {{ include "rvha.fullname" . }}-librecoach-options
# Required (not optional): without it the pod waits, and the kubelet reports
# 'secret "{{ .Values.mosquitto.auth.secret }}" not found'.
- name: rv-mqtt
  secret:
    secretName: {{ .Values.mosquitto.auth.secret }}
    defaultMode: 0444
{{- end -}}

{{/* nginx config for the Supervisor shim (see librecoach-shim.yaml). */}}
{{- define "rvha.supervisorShimConf" -}}
{{- $ha := printf "%s-home-assistant.%s.svc.cluster.local:%v" (include "rvha.fullname" .) .Release.Namespace .Values.homeAssistant.service.port -}}
map $http_upgrade $connection_upgrade {
  default upgrade;
  ''      close;
}

server {
  listen 8080;

  # No X-Forwarded-For: Home Assistant rejects it from untrusted proxies.
  proxy_http_version 1.1;
  proxy_set_header Upgrade $http_upgrade;
  proxy_set_header Connection $connection_upgrade;
  proxy_read_timeout 1d;
  proxy_send_timeout 1d;

  location = /core/websocket {
    proxy_pass http://{{ $ha }}/api/websocket;
  }

  location /core/ {
    proxy_pass http://{{ $ha }}/;
  }

  location = /healthz {
    access_log off;
    return 200 "ok\n";
  }

  location / {
    return 404 "not emulated by the supervisor shim\n";
  }
}
{{- end -}}

{{/*
rvha.hostCidr: one host address from the values as a /32, e.g. (list $ "nodeAddress") -> 192.168.50.87/32.
Fails the render, naming the value, when it is empty.
*/}}
{{- define "rvha.hostCidr" -}}
{{- $ctx := index . 0 }}{{ $key := index . 1 -}}
{{- printf "%s/32" (required (printf "%s is required (see the Network addresses section of values.yaml)" $key) (index $ctx.Values $key)) -}}
{{- end }}

{{/* rvha.mosquittoImage: the broker's image (the mosquitto subchart's values), for containers that need mosquitto_pub. */}}
{{- define "rvha.mosquittoImage" -}}
{{- if not (and .Values.mosquitto.enabled .Values.mosquitto.image) -}}
{{- fail "librecoach.enabled needs mosquitto.enabled: LibreCoach's MQTT client containers use the mosquitto subchart's image, and its broker" -}}
{{- end -}}
{{- printf "%s:%s" .Values.mosquitto.image.repository .Values.mosquitto.image.tag -}}
{{- end }}

{{/*
rvha.inlineScript: a script from files/ as a container's args text, e.g. (list $ "files/npm-install.sh").
The file keeps its #! line and header comment so shellcheck can check it; both are dropped here, as is the
final newline, so the pod gets only the script body. The body must not start with a comment line: it would be
taken for header. A missing or empty file fails the render.
*/}}
{{- define "rvha.inlineScript" -}}
{{- $ctx := index . 0 -}}
{{- $file := index . 1 -}}
{{- $raw := required (printf "rvha.inlineScript: %s is missing or empty" $file) ($ctx.Files.Get $file) -}}
{{- $body := regexReplaceAll "^#![^\n]*\n(#[^\n]*\n)*" $raw "" -}}
{{- $body | trimSuffix "\n" -}}
{{- end }}
