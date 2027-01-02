#!/usr/bin/env bats
# docs/using-home-assistant.md is for people who never open a terminal. notlost-meta's guide and the k3s repo's
# certificate-expired.md link to its sections by anchor, and send people there to switch the app's server address,
# so the sections and those steps must stay. The wording is free to change.

GUIDE="${BATS_TEST_DIRNAME}/../docs/using-home-assistant.md"
README="${BATS_TEST_DIRNAME}/../README.md"
VALUES="${BATS_TEST_DIRNAME}/../charts/rv-home-assistant/values.yaml"

# section TITLE: the text of the "## TITLE" section
section() {
  awk -v t="## $1" '$0 == t {f = 1; next} f && /^## / {exit} f' "$GUIDE"
}

# node_url: the node's own address, from the chart values
node_url() {
  local cidr
  cidr="$(awk '$1 == "nodeCidr:" {print $2}' "$VALUES")"
  printf 'http://%s:8123' "${cidr%/*}"
}

@test "guide: the sections other docs link to exist" {
  for title in 'The Home Assistant app on your phone' \
               "If it says \"can't connect\" or the page does not load" \
               'If the app stops connecting'; do
    [ -n "$(section "$title")" ] || { echo "missing section: $title"; false; }
  done
}

@test "guide: 'If the app stops connecting' gives each server address to switch to, and the way back" {
  s="$(section 'If the app stops connecting')"
  grep -qF 'http://notlost.lan:8123' <<<"$s"
  grep -qF "$(node_url)" <<<"$s"
  grep -qF 'https://ha.rv.buzzuti.com' <<<"$s"
}

@test "guide: 'Good to know' gives the node's own address as the last resort" {
  grep -qF "$(node_url)" <<<"$(section 'Good to know')"
}

@test "guide and README: a level line right after the title" {
  [[ "$(sed -n 3p "$GUIDE")" == '> **Level:** '* ]]
  [[ "$(sed -n 3p "$README")" == '> **Level:** '* ]]
}

@test "README: links the guide" {
  grep -qF '(docs/using-home-assistant.md)' "$README"
}

@test "guide: warns not to remove and re-add the server (that can break phone notifications)" {
  s="$(section 'If the app stops connecting')"
  grep -qi "remove the server" <<<"$s"
  grep -qi 'notifications' <<<"$s"
}
