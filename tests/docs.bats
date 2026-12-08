#!/usr/bin/env bats
# docs/using-home-assistant.md is for people who never open a terminal. The k3s repo's
# certificate-expired.md and the start page send them here for switching the app's server address,
# so those steps must be in it.

GUIDE="${BATS_TEST_DIRNAME}/../docs/using-home-assistant.md"

# section TITLE: the text of the "## TITLE" section
section() {
  awk -v t="## $1" '$0 == t {f = 1; next} f && /^## / {exit} f' "$GUIDE"
}

@test "guide: 'If the app stops connecting' says how to change the server address and back" {
  s="$(section 'If the app stops connecting')"
  [ -n "$s" ]
  grep -qiF 'server' <<<"$s"
  grep -qF 'Companion app' <<<"$s"
  grep -qF 'http://notlost.lan:8123' <<<"$s"
  grep -qF 'http://192.168.50.87:8123' <<<"$s"
  grep -qiF 'back to **https://ha.rv.buzzuti.com**' <<<"$s"
}

@test "guide: never promises the fallback 'always' works, and gives the IP as the last resort" {
  run grep -qiE 'always works' "$GUIDE"
  [ "$status" -ne 0 ]
  grep -qF 'http://192.168.50.87:8123' <<<"$(section 'Good to know')"
}

@test "guide: does not send people to remove and re-add the server (it can break phone notifications)" {
  s="$(section 'If the app stops connecting')"
  run grep -qiE 'nothing is lost' "$GUIDE"
  [ "$status" -ne 0 ]
  grep -qiF "Don't remove the server" <<<"$s"
  grep -qiF 'notifications' <<<"$s"
  grep -qiF 'tell whoever looks after the system' <<<"$s"
}

@test "guide: level line, and role wording" {
  [ "$(sed -n 3p "$GUIDE")" = "> **Level:** Overview" ]
  grep -qF 'tell whoever looks after the system' "$GUIDE"
  grep -qF 'For the household and guests' "$GUIDE"
}

@test "README: level line right after the title" {
  [ "$(sed -n 3p "${BATS_TEST_DIRNAME}/../README.md")" = "> **Level:** How it's built" ]
}

@test "README: links the guide with household wording" {
  grep -qF 'One-pager for the household and guests: [docs/using-home-assistant.md](docs/using-home-assistant.md)' "${BATS_TEST_DIRNAME}/../README.md"
}
