#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Make the MQTT logins for Mosquitto and store them in Secret rv-lab/rv-mqtt.
#
#   ./scripts/set-mqtt-passwords.sh            make them if the Secret lacks either
#   ./scripts/set-mqtt-passwords.sh --rotate   replace both, even if present
#
# Users: homeassistant, librecoach. Keys: homeassistant-password,
# librecoach-password; each is `openssl rand -hex 24` (48 hex characters).
# After writing new ones it restarts Mosquitto, the vehicle bridge and Node-RED,
# which read them only at start; on a fresh node they do not exist yet.
# If the Secret exists but is missing one key, BOTH are regenerated (simplest;
# Home Assistant's MQTT integration then needs the new password).
#
# Passwords are never printed and never on a command line: the manifest goes to
# `kubectl apply --server-side -f -` on stdin (server-side apply keeps them out
# of a last-applied annotation). Read one by hand when needed:
#   kubectl -n rv-lab get secret rv-mqtt -o jsonpath='{.data.homeassistant-password}' | base64 -d
# -----------------------------------------------------------------------------
set -euo pipefail

NAMESPACE="${NAMESPACE:-rv-lab}"
RELEASE="${RELEASE:-rv-home-assistant}"
SECRET="${SECRET:-rv-mqtt}"

rotate=0
case "${1:-}" in
  "") ;;
  --rotate) rotate=1 ;;
  *) echo "usage: $0 [--rotate]" >&2; exit 2 ;;
esac

# Value of one key; empty when the Secret or key is absent. Non-zero only when
# kubectl itself fails (cluster unreachable).
key_value() {
  kubectl -n "$NAMESPACE" get secret "$SECRET" --ignore-not-found \
    -o jsonpath="{.data.$1}"
}

if ! ha_old=$(key_value homeassistant-password) || ! lc_old=$(key_value librecoach-password); then
  echo "cannot reach the cluster with kubectl; nothing changed" >&2
  exit 1
fi

if [[ $rotate -eq 0 && -n $ha_old && -n $lc_old ]]; then
  echo "Secret $NAMESPACE/$SECRET already has both passwords; nothing changed (use --rotate to replace)."
  exit 0
fi

ha_pw=$(openssl rand -hex 24)
lc_pw=$(openssl rand -hex 24)

# printf is a shell builtin, so the values never reach any process's argv.
printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: %s\n  namespace: %s\ntype: Opaque\nstringData:\n  homeassistant-password: "%s"\n  librecoach-password: "%s"\n' \
  "$SECRET" "$NAMESPACE" "$ha_pw" "$lc_pw" |
  kubectl apply --server-side --field-manager=set-mqtt-passwords -f - >/dev/null
unset ha_pw lc_pw

# Each reads the passwords only at start. An Argo CD sync would not restart them: no manifest changed.
readers=()
for d in mosquitto vehicle-bridge node-red; do
  if kubectl -n "$NAMESPACE" get deploy "$RELEASE-$d" >/dev/null 2>&1; then
    readers+=("deploy/$RELEASE-$d")
  fi
done
if [[ ${#readers[@]} -gt 0 ]]; then
  kubectl -n "$NAMESPACE" rollout restart "${readers[@]}"
  # Mosquitto is an optional subchart (mosquitto.enabled); wait only if it is there.
  if [[ " ${readers[*]} " == *" deploy/$RELEASE-mosquitto "* ]]; then
    kubectl -n "$NAMESPACE" rollout status "deploy/$RELEASE-mosquitto" --timeout=300s
  fi
fi

cat <<EOF
Secret $NAMESPACE/$SECRET written with new passwords for users homeassistant and librecoach.
Mosquitto, the vehicle bridge and Node-RED restart with them (on a fresh node they read them at first start).
Next:
  1. Once Mosquitto is running with the new logins: in Home Assistant, Settings > Devices & services >
     MQTT > the three-dot menu > Reconfigure (the broker connection, not Configure), set
     user "homeassistant" and its password. Read the password by hand:
       kubectl -n $NAMESPACE get secret $SECRET -o jsonpath='{.data.homeassistant-password}' | base64 -d
EOF
