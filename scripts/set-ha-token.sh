#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Store a Home Assistant long-lived access token for LibreCoach, restart it and
# check the token works through the Supervisor shim.
#
# Create the token first: Home Assistant -> your profile -> Security ->
# Long-lived access tokens -> Create token. Then, on the mini PC:
#   ./scripts/set-ha-token.sh                 (prompts; input is hidden)
#   HA_TOKEN=... ./scripts/set-ha-token.sh    (non-interactive, e.g. CI)
#
# The token lives only in the cluster Secret - never in git.
# -----------------------------------------------------------------------------
set -euo pipefail

NAMESPACE="${NAMESPACE:-rv-lab}"
RELEASE="${RELEASE:-rv-home-assistant}"
SECRET="${SECRET:-librecoach-ha-token}"

token="${HA_TOKEN:-}"
if [[ -z $token ]]; then
  read -rsp "Home Assistant long-lived access token: " token
  echo
fi
[[ -n $token ]] || { echo "no token given" >&2; exit 1; }
# A long-lived token is a JWT; anything else is a paste mistake, and could break the YAML below.
[[ $token =~ ^[A-Za-z0-9._-]+$ ]] || { echo "that does not look like a Home Assistant token; nothing changed" >&2; exit 1; }

# printf is a shell builtin, so the token never reaches any process's argv (ps would show it).
# Server-side apply keeps it out of the last-applied annotation; --force-conflicts takes over the
# field from the client-side apply this script used before, and the annotation that apply left
# (holding the previous token) is removed.
printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: %s\n  namespace: %s\ntype: Opaque\nstringData:\n  token: "%s"\n' \
  "$SECRET" "$NAMESPACE" "$token" |
  kubectl apply --server-side --force-conflicts --field-manager=set-ha-token -f - >/dev/null
unset token
kubectl -n "$NAMESPACE" annotate secret "$SECRET" kubectl.kubernetes.io/last-applied-configuration- >/dev/null ||
  echo "WARNING: could not remove the Secret's last-applied annotation, which may hold the previous token;" \
    "remove it by hand: kubectl -n $NAMESPACE annotate secret $SECRET kubectl.kubernetes.io/last-applied-configuration-" >&2

# Environment variables are read at start, so restart both consumers.
kubectl -n "$NAMESPACE" rollout restart "deploy/$RELEASE-node-red" "deploy/$RELEASE-vehicle-bridge"
kubectl -n "$NAMESPACE" rollout status "deploy/$RELEASE-node-red" --timeout=300s

# Call Home Assistant exactly the way the flows do: http://supervisor/core/api/
# with SUPERVISOR_TOKEN, from inside the Node-RED pod.
echo "Checking http://supervisor/core/api/ from Node-RED ..."
kubectl -n "$NAMESPACE" exec "deploy/$RELEASE-node-red" -c node-red -- node -e '
  fetch("http://supervisor/core/api/", {
    headers: { Authorization: "Bearer " + process.env.SUPERVISOR_TOKEN },
  })
    .then(async (r) => { console.log(r.status, await r.text()); process.exit(r.ok ? 0 : 1); })
    .catch((e) => { console.error(e.message); process.exit(1); });
'
