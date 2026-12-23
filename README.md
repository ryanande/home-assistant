# home-assistant — RV-C lab on K3s

> **Level:** How it's built

Umbrella Helm chart (`charts/rv-home-assistant`) deploying Mosquitto, Home Assistant Core
and [LibreCoach](https://librecoach.com) (RV-C decoding) on a single-node K3s host with a
SocketCAN adapter on `can0` (RV-C, 250 kbit/s). Deployed by Argo CD straight from `main`.

```
gitops/argocd/argocd-install.yaml      K3s HelmChart that installs Argo CD
gitops/argocd/root-app.yaml            app-of-apps root, applied once
gitops/argocd/apps/*.yaml              one Application per app, synced from git
gitops/k3s-helm-release.yaml           legacy alternative (K3s Helm controller only)
```

## Hardware

GMKtec NucBox K8 Plus (Ryzen 7 8845HS, DDR5, 1 TB NVMe, 2× Intel I226-V 2.5 GbE) +
DSD TECH SH-C31G USB-CAN adapter (candleLight / `gs_usb`). Everything needed is in
Ubuntu 24.04's stock kernel; no extra drivers.

## Fresh install

**1. BIOS** (press `Del` or `Esc` at power-on)
- **Auto Power On after AC loss: enabled.** The PC comes back by itself whenever coach power is restored.
- **Power mode: Silent (35 W) or Balanced (54 W).** This stack idles at a few percent CPU; save the battery.

**2. Ubuntu Server 24.04 or 26.04 LTS** (USB installer from ubuntu.com)
- Wired Ethernet on either port; give it a DHCP reservation on your router.
- Storage: *Use an entire disk* with the default LVM layout. The installer only gives `/`
  100 GiB; the bootstrap script grows it to the whole disk.
- Tick **Install OpenSSH server**. Skip the featured snaps (no Docker or MicroK8s).

**3. Bootstrap** (over SSH, with the CAN adapter plugged in if you have it)

```bash
git clone https://github.com/ryanande/home-assistant.git
cd home-assistant
sudo ./bootstrap.sh
```

It takes about 10 minutes and is safe to re-run. It installs K3s and Argo CD, then Argo CD deploys Mosquitto, the CAN bridge and Home Assistant from
this repo. At the end it prints the URLs, the Argo CD `admin` password and the CAN
status. `./bootstrap.sh --help` lists the settings (timezone, K3s version, ...).

**4. Finish in the browser**
- Home Assistant: do onboarding at `http://notlost.lan:8123` (or `http://<mini-pc-ip>:8123`):
  create your account. Then turn on the reverse-proxy settings so `https://ha.rv.buzzuti.com`
  works (see "Home Assistant at https://ha.rv.buzzuti.com"), and set Home Assistant's own URL:
  Settings → System → Network → Home Assistant URL, `https://ha.rv.buzzuti.com` for both local
  and internet. Then Settings → Devices &
  Services → Add Integration → MQTT → broker
  `rv-home-assistant-mosquitto.rv-lab.svc.cluster.local`, port `1883`, user `homeassistant`, and the
  password `bootstrap.sh` made (see "MQTT logins" for the command that reads it).
- LibreCoach: in Home Assistant open your profile → Security → Long-lived access tokens →
  Create token, then on the mini PC run `./scripts/set-ha-token.sh` and paste it. The script
  stores it in a cluster Secret (never in git), restarts LibreCoach and checks it works.
- Argo CD `https://<mini-pc-ip>:8443` (self-signed certificate): log in as `admin`; read the
  first-run password on the node with
  `kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d`.
  Then change the password (UI: User Info → Update Password, or `argocd account update-password`), then delete the
  first-run Secret: `kubectl -n argocd delete secret argocd-initial-admin-secret`. Until you do,
  `bootstrap.sh`'s summary warns that the password is still the first-run one.

**Troubleshooting**
- `can0` missing: this repo does not set up CAN. On the node, notlost-libre's
  `node-provisioning/setup_node.sh` does (udev rule + `can-up@can0`, 250 kbit/s); run it, plug in
  the adapter, then check with `ip -details link show can0` and `candump can0`.
- Ethernet link drops on the I226-V ports are a known issue with Energy Efficient
  Ethernet; `sudo ethtool --set-eee <iface> eee off` fixes it if you see it.

## Offline rebuild

`notlost-libre`'s `node-backup` writes an offline rebuild bundle to a USB drive; its `rebuild.sh`
runs this script with no internet as `OFFLINE_BUNDLE=<bundle dir> ./bootstrap.sh`. In that mode it
skips the internet check and `apt-get update` (apt already points at the bundle), checks every bundle
file it uses against the sha256 in the bundle's `MANIFEST` before using any of it, installs K3s
through its air-gap path (binary and images from the bundle, pinned to the bundle's K3s version),
installs Argo CD from the bundled chart (copied to K3s's `server/static/charts/` and served by
the K3s API instead of the argo-helm repo), and installs
`charts/rv-home-assistant` directly with Helm using the values from
`gitops/argocd/apps/rv-home-assistant.yaml`. It also seeds Node-RED's npm modules into its volume,
since the `npm-install` init container cannot fetch them offline.

Once the node is back online, hand the apps to Argo CD once:

```bash
sudo ./bootstrap.sh --adopt
```

This applies the root app, waits until Argo CD reports `rv-home-assistant` Synced, then deletes the
Helm release records (`owner=helm` secrets) so Helm no longer claims the resources.
After `--adopt`, `argocd.yaml` in K3s's manifests keeps its offline (static chart) form until the
next Argo CD version bump copies the repo file again.

Firewall and LAN-only Services: `firewall` opens SSH, 8123 and 8443 to the LAN subnet only
(`LAN_CIDR`, else the subnet of a wired interface, never Wi-Fi; none known: it warns and changes
nothing), then removes the old any-source rules, each only while `ufw status` lists its LAN rule.
Home Assistant's LoadBalancer takes the same range from the chart value `lanCidr` and allocates no
NodePort. Argo CD's install file (`gitops/argocd/argocd-install.yaml`, `server.service.loadBalancerSourceRanges`)
is **not synced by Argo CD**: copy it again to `/var/lib/rancher/k3s/server/manifests/argocd.yaml` to apply a
change.

Both LoadBalancers also admit `nodeLocalCidr` (`10.42.0.1/32`, the cni0 address). K3s ServiceLB
enforces the source ranges inside its svclb pod, and the node's own requests to `127.0.0.1`
(`localhost:8123`, and the `*.rv.buzzuti.com` names that the node's `/etc/hosts` points at
`127.0.0.1`) arrive there masqueraded to `10.42.0.1`, outside the LAN. Without it the node's own
desktop loses Home Assistant and Argo CD.

The LAN subnet and the node's address live in four places; change all of them together if the LAN
or the node's address changes:

| Value | File | Applied by |
|---|---|---|
| `lanCidr` (LAN subnet) | `charts/rv-home-assistant/values.yaml` | Argo CD sync |
| `networkPolicy.nodeCidr` (node's LAN address, `/32`) | `charts/rv-home-assistant/values.yaml` | Argo CD sync |
| `server.service.loadBalancerSourceRanges` | `gitops/argocd/argocd-install.yaml` | copy to `/var/lib/rancher/k3s/server/manifests/argocd.yaml` (not synced) |
| edge `lanCidr` | notlost-k3s-containers `charts/edge/values.yaml` | Argo CD sync |

If `networkPolicy.nodeCidr` is wrong, the vehicle bridge (host network) silently loses MQTT.

The argo-cd chart has no value for `allocateLoadBalancerNodePorts`, and Kubernetes does not release
NodePorts that are already allocated when it turns false: the `nodePort` fields must be removed.
One time, after the sync (on a rerun, "The request is invalid" or "does not exist" means already released;
each patch sets `allocateLoadBalancerNodePorts: false` itself, because while it is still `true` Kubernetes keeps
the NodePort and answers "patched (no change)";
these are safe only with `externalTrafficPolicy: Cluster`, the default):

```bash
kubectl -n argocd patch svc argocd-server --type json -p '[{"op":"replace","path":"/spec/allocateLoadBalancerNodePorts","value":false},{"op":"remove","path":"/spec/ports/0/nodePort"},{"op":"remove","path":"/spec/ports/1/nodePort"}]'
kubectl -n rv-lab patch svc rv-home-assistant-home-assistant --type json -p '[{"op":"replace","path":"/spec/allocateLoadBalancerNodePorts","value":false},{"op":"remove","path":"/spec/ports/0/nodePort"}]'
kubectl get svc -A -o wide   # no 3xxxx NodePort left on either
```

(Home Assistant's chart renders `allocateLoadBalancerNodePorts: false` itself; the live Service is
`rv-home-assistant-home-assistant` in `rv-lab`; confirm with `kubectl -n rv-lab get svc` before patching.)

Tests (stubs only, nothing is installed): `bats tests && shellcheck bootstrap.sh`.

## LibreCoach without the Supervisor

LibreCoach ships as a Home Assistant OS add-on whose installer drives the HA Supervisor.
This chart runs LibreCoach's own code **unmodified** and supplies the few things it expects
from the add-on environment instead:

| LibreCoach expects | Provided by |
|---|---|
| broker at `core-mosquitto` | a Service alias for the chart's Mosquitto |
| `http://supervisor/core/...` (REST + websocket) | `supervisor` Service → nginx proxy to Home Assistant's API |
| `SUPERVISOR_TOKEN` | the `librecoach-ha-token` Secret (`scripts/set-ha-token.sh`) |
| `/data/options.json` | ConfigMap rendered from `librecoach.options`; an init container fills in the MQTT password from Secret `rv-mqtt` |
| retained `librecoach/config/*` toggles | an init container of the Node-RED pod |
| Node-RED add-on with the flows | Node-RED pod; flows copied from the pinned LibreCoach image |

`vehicle_bridge` (CAN ↔ MQTT) and the Node-RED flows (the RV-C decoder) both come from
`ghcr.io/backroads4me/amd64-librecoach:<librecoach.version>`, so they always match.

- **Upgrade LibreCoach**: bump `librecoach.version` in `gitops/argocd/apps/rv-home-assistant.yaml`.
  The CI test (`.github/workflows/test-stack.yaml`) runs on every change; check it before merging.
- **Node-RED editor**: not exposed. `kubectl -n rv-lab port-forward svc/rv-home-assistant-node-red 1880`,
  then http://localhost:1880. LibreCoach replaces the flows on every start (edits are backed up to
  `/config/librecoach-backups`); set `librecoach.nodeRed.preventFlowUpdates: true` to keep edits.
- **Victron Cerbo GX**: on the GX, Settings → Services → enable MQTT on LAN, and give it a DHCP
  reservation. Then set `librecoach.options.victron_enabled: true` and
  `librecoach.victron.gxAddress: <cerbo-ip>` (the flows look for `venus.local`, which pods can't resolve).
- **Not wired up yet**: Bluetooth devices (Micro-Air, Hughes) need Home Assistant Bluetooth access.

## Home Assistant at https://ha.rv.buzzuti.com

The chart adds a Traefik `IngressRoute` (`ha`, entrypoint `websecure`) from
`https://ha.rv.buzzuti.com` to the Home Assistant Service on 8123. Traefik's default certificate
(a wildcard for `*.rv.buzzuti.com`, loaded from another repo) does the TLS, so the route has no
certificate of its own. `http://<mini-pc-ip>:8123` and `http://notlost.lan:8123` keep working
unchanged. Values: `homeAssistant.ingress.enabled` / `.host`.

**Home Assistant must trust Traefik as a reverse proxy, or that address answers 400** (its log says
"A request from a reverse proxy was received ..., but your HTTP integration is not set-up for
reverse proxies"). Since Home Assistant 2026.x this is a setting inside Home Assistant, kept with
its data (`/config/.storage/http`), not something in `configuration.yaml`: Home Assistant imports
an `http:` block from YAML once, then ignores it. Set it once per install:

1. Open Home Assistant at `http://notlost.lan:8123` and sign in as an administrator.
2. Settings → System → Network. Turn on the reverse-proxy setting (use the `X-Forwarded-For`
   header) and add `10.42.0.0/16` as a trusted proxy: that is the K3s pod network, where Traefik's
   requests come from. Save.
3. Home Assistant restarts with the new settings as a trial. When it is back, confirm (keep) them
   before the trial runs out, or it goes back to the old settings by itself.
4. Check: `https://ha.rv.buzzuti.com` opens the login page.

This survives restarts and upgrades (it is on the PVC). A rebuild from an empty PVC needs it again.

**The old managed block.** Earlier versions of this chart wrote a marked `http:` block
(`# BEGIN rv-home-assistant chart: reverse proxy ...` to `# END rv-home-assistant chart`) into
`configuration.yaml`. Home Assistant ignores it and shows the repair issue "HTTP YAML configuration
is ignored after migration" while it is there. An init container (`remove-proxy-block`, script
`charts/rv-home-assistant/files/remove-proxy-block.sh`) removes it on the next pod start. It touches
only one complete BEGIN/END pair, keeps every other byte, and leaves the file alone (and logs why:
`kubectl -n rv-lab logs deploy/<release>-home-assistant -c remove-proxy-block`) if the markers are
unpaired or repeated. It fails open: Home Assistant starts whatever happens. Your own `http:` key,
if any, is never touched; Home Assistant now ignores that too, so delete it by hand.

- **Companion app**: server address `https://ha.rv.buzzuti.com` (fallback
  `http://notlost.lan:8123`).
- One-pager for the household and guests: [docs/using-home-assistant.md](docs/using-home-assistant.md).
- Needs the Traefik `IngressRoute` CRD (`traefik.io/v1alpha1`, bundled with K3s's Traefik).
- Tests: `bats tests` (stubs only; run in CI). Run `tests/remove-proxy-block.bats` with BusyBox
  `sh` first on `PATH` to check the script against the HA image's shell.

## MQTT logins

Mosquitto has two logins, `homeassistant` and `librecoach`, each with its own password. The passwords are
made on the node, never in git or values: `scripts/set-mqtt-passwords.sh` generates them and stores them in
Secret `rv-mqtt` (namespace `rv-lab`, keys `homeassistant-password` and `librecoach-password`).
`bootstrap.sh` runs it before the apps start; it keeps an existing Secret, so reruns change nothing.

- **Mosquitto**: an init container hashes both logins into a password file (in memory) with
  `mosquitto_passwd`; the broker never sees the Secret. Anonymous access is **off**
  (`mosquitto.allowAnonymous: false`): every client logs in. Even if it is set back on, a client that
  sends a wrong password is refused.
- **LibreCoach**: `options.json` in the ConfigMap carries `"mqtt_pass": "@MQTT_PASS@"`. An init container
  (`mqtt-login`) in the vehicle_bridge and Node-RED pods writes the real file into an in-memory volume,
  which the main container mounts at `/data/options.json`. LibreCoach's Node-RED `settings.js` sets the
  flows' broker login to its built-in default; the chart appends lines that take it from
  `/data/options.json` instead. `publish-config` logs in with the same password.
- **Home Assistant**: its MQTT connection lives in its UI (stored in `/config/.storage`), not in this chart.
  It must use the `homeassistant` login before anonymous access goes off, or it loses MQTT. Set it by hand, once: Settings → Devices & services → MQTT → Reconfigure, user `homeassistant`, and the
  password read on the node with
  `kubectl -n rv-lab get secret rv-mqtt -o jsonpath='{.data.homeassistant-password}' | base64 -d`.
- The Secret is mounted only in those init containers and is required. Until it exists the pods wait,
  and `kubectl -n rv-lab get events` says `secret "rv-mqtt" not found`; if a key is missing, the init
  container's log says to run `scripts/set-mqtt-passwords.sh`.

**Rollout on a running coach** (in this order, watching RV-C entities update in Home Assistant after
each step):

1. On the node, run `scripts/set-mqtt-passwords.sh` **before** Argo CD syncs the chart that adds the
   logins.
2. Sync the release that adds the logins (anonymous access still on there): Mosquitto and the
   LibreCoach pods restart with the logins, and Home Assistant keeps working anonymously.
3. Set Home Assistant's MQTT integration to user `homeassistant` as above. **Do this first.**
4. Only then sync the release that turns anonymous access off (`mosquitto.allowAnonymous: false`, the
   chart's value now). To roll back, set it to `true`.

**Network policies** (`networkPolicy` in `charts/rv-home-assistant/values.yaml`, defence in depth; the
login is the real control): only Home Assistant, the LibreCoach pods, the node and the cni0 address may
open Mosquitto's port, and only Traefik, ServiceLB, the LibreCoach pods, the node, cni0 and the LAN
subnet (`lanCidr`, `192.168.50.0/24`) may open Home Assistant's. The LAN subnet is needed for
`http://notlost.lan:8123`: kube-proxy hands the LoadBalancer address to the pod with the client's own
address, not through the ServiceLB pod. The vehicle bridge runs on the host network and is admitted by the node's LAN
address, `networkPolicy.nodeCidr` (`192.168.50.87/32`): **change it if the node's address changes, or
the bridge loses MQTT** (silently: RV-C entities stop updating).

**Change the passwords**: `scripts/set-mqtt-passwords.sh --rotate`, then
`kubectl -n rv-lab rollout restart deploy/rv-home-assistant-mosquitto deploy/rv-home-assistant-vehicle-bridge deploy/rv-home-assistant-node-red`
(pods read the Secret only when they start), then enter the new `homeassistant` password in Home Assistant.

## Day-to-day

- **Change the deployment**: edit `charts/rv-home-assistant/` or the values in
  `gitops/argocd/apps/rv-home-assistant.yaml`, push to `main`. Argo CD syncs within ~2 minutes;
  manual changes made with `kubectl` are reverted (self-heal).
- **Add an app**: commit a new Application manifest under `gitops/argocd/apps/` and list it in
  `kustomization.yml` there (CI fails if it is missing). Keep that file a plain list (no `namePrefix`, labels
  or patches) and give each Application a single `spec.source` with a git `repoURL`: on the RV node the root
  app may be pointed at the local Forgejo, and that redirect (`notlost-libre`'s `lib/forgejo-argocd.sh`)
  relies on both.
- **Add an image, chart or download step**: add it to `notlost-libre`'s `node-backup` too, or an offline
  rebuild will not have it.
- **Upgrade Argo CD**: bump `version` in `gitops/argocd/argocd-install.yaml`, copy it to the node again.
  `bootstrap.sh` skips the Argo CD install when the Application CRD already exists, so it never
  overwrites an Argo CD installed by something else.
- **Root app renamed** (`root` -> `rv-home-assistant-root`): re-running `bootstrap.sh` migrates it automatically. To do it by hand, run
  `kubectl apply -f gitops/argocd/root-app.yaml`, then
  `kubectl -n argocd delete application root --cascade=orphan` (the children keep running).

`.github/workflows/release-chart.yaml` still lints every chart change and publishes chart
releases to `https://ha.buzzuti.com` for the legacy path; Argo CD does not need them.
