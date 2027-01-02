#!/bin/bash
# Init container npm-install (templates/librecoach-nodered.yaml): install the flows' npm dependencies from
# LibreCoach's package.json. Tolerates no internet (common in an RV) once they are installed.
# shellcheck disable=SC2164 # fix (cd /config || exit 1) in the PR that moves the MQTT scripts: it changes the pod
cd /config
if npm install --omit=dev --no-audit --no-fund --no-update-notifier --cache /config/.npm; then
  echo "npm dependencies up to date"
elif [ -d node_modules/node-red-contrib-home-assistant-websocket ]; then
  echo "npm install failed (offline?) - using previously installed modules"
else
  echo "npm install failed and no modules are installed yet" >&2
  exit 1
fi
