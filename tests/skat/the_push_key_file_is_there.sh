#!/usr/bin/env bash
# skat's sender of push messages does not start without its signing key: the file that SKAT_WEB_PUSH_KEY_FILE of the
# applied Deployment names is there and not empty in skat's container. The cell reads no byte of it.
set -euo pipefail
# shellcheck source=../network/applied_app_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../network/applied_app_pod.sh"

applied_app_pod skat
key_file="$(jq --raw-output '.items[0].spec.containers[] | select(.name == "skat") | .env[] | select(.name == "SKAT_WEB_PUSH_KEY_FILE") | .value' <<<"$pod_json")"
[ -n "$key_file" ] || fail "skat's container carries no SKAT_WEB_PUSH_KEY_FILE"
kubectl --namespace skat exec deployment/skat --container skat -- test -s "$key_file" ||
  fail "$key_file, which SKAT_WEB_PUSH_KEY_FILE names, is absent or empty in skat's container"
echo "skat's container holds a file of some bytes at $key_file, which SKAT_WEB_PUSH_KEY_FILE names"
