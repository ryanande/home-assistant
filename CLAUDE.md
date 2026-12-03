# CLAUDE.md

## Passport
- **Identity:** RV-C lab on the RV's single-node K3s: one umbrella Helm chart (`charts/rv-home-assistant`) deploying Mosquitto, Home Assistant Core and LibreCoach (RV-C CAN decoding), plus the host bootstrap that builds that node.
- **Owns:** the Home Assistant stack and its chart; `bootstrap.sh` (fresh install of K3s and Argo CD; no CAN setup); Argo CD install (`gitops/argocd/argocd-install.yaml`, skipped when Argo CD already exists) and the `rv-home-assistant-root` app-of-apps.
- **Does not own:** other services on the cluster (`notlost-k3s-containers`); workstation and node provisioning (`notlost-libre`). `notlost-libre` is the only owner of CAN (`can0`, 250 kbit/s, udev rule + `can-up@can0`, K3s waits for the link) and tunes the K3s this bootstrap installs.
- **Depends on / depended on by:** shares the cluster and Argo CD pattern with `notlost-k3s-containers`; external: LibreCoach image `ghcr.io/backroads4me/amd64-librecoach`, DSD TECH candleLight CAN adapter, optional Victron Cerbo GX.
- **Deploys to / runs on:** K3s on a GMKtec NucBox K8 Plus (Ubuntu 24.04/26.04), synced by Argo CD from `main` (self-heal: manual `kubectl` edits are reverted).
- **Entry points:** `README.md`; `bootstrap.sh`; `gitops/argocd/apps/rv-home-assistant.yaml` (values, `librecoach.version`); `charts/rv-home-assistant/`; `.github/workflows/test-stack.yaml`.
- **Hard rules:** change the deployment by pushing to `main`, not by `kubectl`; never set `RestartSec`/`restart-ms` on `can0` (the `gs_usb` driver rejects it and the link stays down); secrets (HA token) live in cluster Secrets via `scripts/set-ha-token.sh`, never in git; LibreCoach runs unmodified, the chart supplies its Supervisor expectations; bump `librecoach.version` only after CI passes.
- **Offline mode:** `OFFLINE_BUNDLE=<dir> ./bootstrap.sh` installs with no internet (run by `notlost-libre`'s `rebuild.sh`); `--adopt` hands the rebuilt cluster back to Argo CD. Adding an image, chart or download step: also check `notlost-libre`'s `node-backup`, which must bundle it.
- **Forgejo redirect:** a new Application under `gitops/argocd/apps/` must also be listed in `kustomization.yml` there (the render check enforces it); keep that file a plain list (no namePrefix, labels or patches) and each child on a single `spec.source` with a git `repoURL`. On the RV node the root app may be patched to read from the local Forgejo (owned by `notlost-libre` `lib/forgejo-argocd.sh`).
- **Docs:** `README.md` (install, LibreCoach without Supervisor, day-to-day).
