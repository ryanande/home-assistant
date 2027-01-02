# CLAUDE.md

## Passport
- **Identity:** Home Assistant, Mosquitto and LibreCoach (RV-C decoding) for the RV, as one umbrella Helm chart, plus the bootstrap that installs K3s and Argo CD on the node.
- **Owns:** `charts/rv-home-assistant`; `bootstrap.sh`; the Argo CD install (`gitops/argocd/argocd-install.yaml`, skipped when Argo CD already exists); the `rv-home-assistant-root` app-of-apps.
- **Does not own:** other services on the cluster and the wildcard certificate (`notlost-k3s-containers`); CAN (`can0`), K3s tuning and host provisioning (`notlost-libre`).
- **Depends on / depended on by:** `notlost-libre` brings up `can0`, and its `rebuild.sh` runs `bootstrap.sh`; `notlost-k3s-containers` runs on this cluster. External: the LibreCoach image, a candleLight (`gs_usb`) CAN adapter, optionally a Victron Cerbo GX.
- **Deploys to / runs on:** the RV node's K3s, synced by Argo CD from `main` (self-heal).
- **Entry points:** `README.md`, `gitops/argocd/apps/rv-home-assistant.yaml` (this RV's overrides), `charts/rv-home-assistant/values.yaml` (every setting, `librecoach.version` included), `charts/rv-home-assistant/`, `.github/workflows/test-stack.yaml`.
- **Hard rules:**
  - Change the deployment by pushing to `main`; Argo CD reverts manual `kubectl` edits.
  - Never set `RestartSec` or `restart-ms` on `can0`: the `gs_usb` driver rejects it and the link stays down.
  - The node's address and LAN subnet live in several files; change them together ([table](README.md#offline-rebuild)), or the vehicle bridge silently loses MQTT.
  - Mosquitto refuses anonymous logins (`allowAnonymous: false`); keep it that way.
  - Secrets never go in git; `scripts/set-ha-token.sh` and `scripts/set-mqtt-passwords.sh` make them on the node.
  - LibreCoach runs unmodified (the chart supplies what it expects from a Supervisor); bump `librecoach.version` only after CI passes.
- **Read first when:** adding an app, image or download: [Day-to-day](README.md#day-to-day); working on the HTTPS name or proxy settings (set in Home Assistant's UI, not YAML): [HTTPS](README.md#home-assistant-at-httpsharvbuzzuticom); working on MQTT: [MQTT logins](README.md#mqtt-logins); working on the offline install: [Offline rebuild](README.md#offline-rebuild).
- **Docs:** `README.md`; `docs/using-home-assistant.md` (for the household).
- **Docs to update:** if a change adds, removes or renames a service, or changes its address, port, login or who can reach it, update [`rv-services.md`](https://github.com/ryanande/notlost-meta/blob/main/ecosystem/rv-services.md) and the pages in [`guide/`](https://github.com/ryanande/notlost-meta/tree/main/guide) that describe it, in a notlost-meta pull request. Every pull request description here ends with a `Docs:` line: a link to that pull request, or `Docs: none needed` and why.
