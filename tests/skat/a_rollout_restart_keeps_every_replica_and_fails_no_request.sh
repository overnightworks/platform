#!/usr/bin/env bash
# skat, as the layer applied it, has every replica Ready, and a rollout restart keeps every replica available in every
# status the Deployment reports from the restart's start to its end and fails no request of a client that holds the
# route cookie: GETs of /login and POSTs its gate refuses, without a pause between them. Needs TUNNEL_NAMESPACE.
set -Eeuo pipefail
trap 'echo "::error::the command \`$BASH_COMMAND\` ended with a failure at line $LINENO"' ERR
# shellcheck source=../ingress/cookie_holders.sh
source "$(dirname "${BASH_SOURCE[0]}")/../ingress/cookie_holders.sh"

cleanup() {
  local cell_status=$?
  delete_holders
  end_deletions "$cell_status"
}
trap 'cleanup' EXIT

replicas="$(kubectl --namespace skat get deployment skat -o jsonpath='{.spec.replicas}')"
holders_start skat-holders skat.hallucinai.de "$replicas" /login /api/tables "" 0
holders_ready skat-holders
old_pods skat app.kubernetes.io/name=skat
"$(dirname "${BASH_SOURCE[0]}")/../rollout_keeps_every_replica.sh" skat skat
await_old_pods_gone skat
holders_stop skat-holders
holders_fail_no_request skat-holders "$replicas" '200|429' '403|429'
