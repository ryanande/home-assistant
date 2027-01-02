#!/usr/bin/env bats
# Every version the node runs is pinned exactly, so Renovate (run from notlost-meta) can propose
# updates as PRs and the offline backup copies a known set. Versions outside standard manifests carry a
# "# renovate: datasource=... depName=..." comment on the line directly above them.

ROOT="${BATS_TEST_DIRNAME}/.."
VALUES="${ROOT}/charts/rv-home-assistant/values.yaml"
ALL_VALUES=(${ROOT}/charts/rv-home-assistant/values.yaml ${ROOT}/charts/rv-home-assistant/charts/*/values.yaml)
ANNOTATED=(bootstrap.sh charts/rv-home-assistant/Chart.yaml charts/rv-home-assistant/values.yaml gitops/argocd/apps/rv-home-assistant.yaml gitops/argocd/argocd-install.yaml)

@test "pins: chart images use exact versions (no floating tags)" {
  run grep -nE '^\s*tag:\s*"?(stable|latest|[0-9]+|[0-9]+\.[0-9]+)(-alpine)?"?\s*(#.*)?$' "${ALL_VALUES[@]}"
  [ "$status" -eq 1 ]
}

@test "pins: single-string image values (repo:tag) use exact versions" {
  run grep -nE '^\s*[A-Za-z]+Image:\s*"?[a-z0-9./_-]+:(stable|latest|[0-9]+|[0-9]+\.[0-9]+)(-alpine)?"?\s*(#.*)?$' "${ALL_VALUES[@]}"
  [ "$status" -eq 1 ]
}

@test "pins: Chart appVersion equals the Home Assistant tag" {
  tag=$(awk '/home-assistant\/home-assistant/{f=1} f&&/tag:/{gsub(/"/,"",$2); print $2; exit}' "$VALUES")
  [ -n "$tag" ]
  grep -qx "appVersion: \"${tag}\"" "${ROOT}/charts/rv-home-assistant/Chart.yaml"
}

@test "pins: K3S_VERSION defaults to an exact version, and an explicit empty value keeps the channel" {
  line=$(grep -E '^K3S_VERSION=' "${ROOT}/bootstrap.sh")
  [[ "$line" =~ ^K3S_VERSION=\"\$\{K3S_VERSION-v[0-9]+\.[0-9]+\.[0-9]+\+k3s[0-9]+\}\"$ ]]
  pin=$(K3S_VERSION= bash -c "$line; printf %s \"\$K3S_VERSION\"")
  [ -z "$pin" ]
  pin=$(unset K3S_VERSION; bash -c "$line; printf %s \"\$K3S_VERSION\"")
  [ -n "$pin" ]
}

@test "pins: every renovate annotation is followed by a value line" {
  for f in "${ANNOTATED[@]}"; do
    run awk '/# renovate: /{getline n; if (n !~ /(=|: )"?[^" ]+"?/) {print FILENAME": "n; bad=1}} END{exit bad}' "${ROOT}/${f}"
    [ "$status" -eq 0 ]
  done
}

@test "pins: each custom pin carries its renovate annotation" {
  # depName, then the file that pins it. Adding another annotated pin needs no change here.
  while read -r dep file; do
    grep -qE "depName=${dep//./\\.}([[:space:]]|$)" "${ROOT}/${file}" ||
      { echo "no renovate annotation for ${dep} in ${file}"; false; }
  done <<'PINS'
k3s-io/k3s bootstrap.sh
ghcr.io/home-assistant/home-assistant charts/rv-home-assistant/Chart.yaml
ghcr.io/backroads4me/amd64-librecoach charts/rv-home-assistant/values.yaml
ghcr.io/backroads4me/amd64-librecoach gitops/argocd/apps/rv-home-assistant.yaml
argo-cd gitops/argocd/argocd-install.yaml
PINS
}
