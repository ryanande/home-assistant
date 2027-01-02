#!/usr/bin/env bats
# bootstrap.sh closes the argo-cd Service's NodePorts. Its chart has no value for allocateLoadBalancerNodePorts,
# and NodePorts skip loadBalancerSourceRanges, so without this a rebuilt node keeps them open (ufw aside).
# Against stubs only. Run from the repo root:  bats tests

bats_require_minimum_version 1.5.0

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
  : > "$STUB_LOG"
  # shellcheck source=../bootstrap.sh
  source "$REPO/bootstrap.sh"
  trap - ERR
  PATH="$BATS_TEST_DIRNAME/stubs:$PATH"
}

patches() { grep ' patch svc argocd-server ' "$STUB_LOG" || true; }

@test "both NodePorts open: one patch turns allocation off and removes each" {
  export STUB_ARGOCD_NODEPORTS='30080\n30443\n'
  run argocd_close_nodeports
  [ "$status" -eq 0 ]
  [ "$(patches | wc -l)" -eq 1 ]
  p="$(patches)"
  [[ "$p" == *'{"op":"add","path":"/spec/allocateLoadBalancerNodePorts","value":false}'* ]]
  [[ "$p" == *'{"op":"remove","path":"/spec/ports/0/nodePort"}'* ]]
  [[ "$p" == *'{"op":"remove","path":"/spec/ports/1/nodePort"}'* ]]
  [[ "$output" != *WARNING* ]]
}

@test "already closed (a second bootstrap run): nothing is patched" {
  export STUB_ARGOCD_NODEPORTS='\n\n'
  run argocd_close_nodeports
  [ "$status" -eq 0 ]
  [ -z "$(patches)" ]
}

@test "only the second port has one: only that one is removed" {
  export STUB_ARGOCD_NODEPORTS='\n30443\n'
  run argocd_close_nodeports
  [ "$status" -eq 0 ]
  p="$(patches)"
  [[ "$p" != *'/spec/ports/0/nodePort'* ]]
  [[ "$p" == *'{"op":"remove","path":"/spec/ports/1/nodePort"}'* ]]
}

@test "the patch fails: a warning naming the fix, and bootstrap goes on" {
  export STUB_ARGOCD_NODEPORTS='30080\n30443\n' STUB_PATCH_FAIL=1
  run argocd_close_nodeports
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING"*"NodePort"* ]]
  [[ "$output" == *"README"* ]]
}

@test "install_argocd closes the NodePorts after Argo CD is up" {
  export STUB_ARGOCD_NODEPORTS='30080\n30443\n' WAIT_TIMEOUT=0
  run install_argocd
  [ "$status" -eq 0 ]
  [ "$(grep -n 'rollout status statefulset/argocd-application-controller' "$STUB_LOG" | cut -d: -f1)" -lt \
    "$(grep -n ' patch svc argocd-server ' "$STUB_LOG" | cut -d: -f1)" ]
}

@test "the argocd-server Service cannot be read: a warning, bootstrap goes on" {
  export STUB_NO_ARGOCD_SVC=1
  run argocd_close_nodeports
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING"*"argocd-server"* ]]
  [ -z "$(patches)" ]
}
