#!/usr/bin/env bash
# presentator's web, as the layer applied it, has every replica Ready, and a rollout restart keeps every replica
# available in every status the Deployment reports from the restart's start to its end and fails no request of a client
# that holds the route cookie: GETs of /health, its one public answer that is no page load, and POSTs its gate refuses,
# without a pause between them. Needs TUNNEL_NAMESPACE.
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

rollout_fails_no_request presentator web presentator.hallucinai.de /health /api/sources 200 '403|429'
