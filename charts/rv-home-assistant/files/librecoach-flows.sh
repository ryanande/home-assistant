#!/bin/sh
# Init container librecoach-flows (templates/librecoach-nodered.yaml), run with sh -e: install LibreCoach's
# flows, data files and settings from its image, as the add-on's init-nodered.sh does.
# Env: LIBRECOACH_VERSION, PREVENT_FLOW_UPDATES. Mounts: the Node-RED volume at /config and /share.
# shellcheck disable=SC2336 # fix (cp -R) in the PR that moves the MQTT scripts: it changes the pod
SRC=/opt/librecoach-project
DATA=/config/projects/librecoach-node-red
mkdir -p "$DATA/data" /share/.librecoach-preserve
cp -r "$SRC/data/." "$DATA/data/"
cp "$SRC/LICENSE" "$DATA/LICENSE"
if [ "$PREVENT_FLOW_UPDATES" = "true" ] && [ -f /config/flows.json ]; then
  echo "preventFlowUpdates=true: keeping existing flows.json"
else
  if [ -f /config/flows.json ] && ! cmp -s /config/flows.json "$SRC/artifact/flows.json"; then
    BK="/config/librecoach-backups/$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$BK" && cp /config/flows.json "$BK/"
    echo "flows.json differed from LibreCoach $LIBRECOACH_VERSION; previous copy saved to $BK"
  fi
  cp "$SRC/artifact/flows.json" /config/flows.json
  cp "$SRC/flows_cred.json" /config/flows_cred.json
fi
cp "$SRC/package.json" /config/package.json
cp "$SRC/data/settings.js" /config/settings.js
# LibreCoach's settings.js sets MQTT_USER/MQTT_PASS (the flows' broker
# login) to its built-in defaults. These lines run after it and take
# the login from /data/options.json (mqtt-login), so no password is
# stored on this volume.
cat >> /config/settings.js <<'EOF'

// rv-home-assistant chart: MQTT login from Secret rv-mqtt, via /data/options.json.
(function () {
  var o = JSON.parse(require("fs").readFileSync("/data/options.json", "utf8"));
  process.env.MQTT_USER = o.mqtt_user;
  process.env.MQTT_PASS = o.mqtt_pass;
})();
EOF
echo "$LIBRECOACH_VERSION" > /config/.librecoach-version
chown -R 1000:1000 /config /share
echo "LibreCoach $LIBRECOACH_VERSION flows installed"
