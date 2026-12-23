#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=../network/applied_app_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../network/applied_app_pod.sh"

applied_app_pod board
images="$(jq --raw-output '.items[0].spec | [.containers[].image, .initContainers[].image] | unique | .[]' <<<"$pod_json")"
[[ $images =~ ^ghcr[.]io/${GITHUB_REPOSITORY_OWNER,,}/board:[^[:space:]@]+@sha256:[0-9a-f]{64}$ ]] ||
  fail "board's containers run '$images', not one full app ref"
echo "board is Available with one Ready pod, every container at $images"

# The pod holds no forge credential and no service-account token: it mounts no token, reads no Secret but its Postgres'
# password file, its own sign-in secrets and its bucket's key, projects nothing but Secrets, and its image is pulled by the
# kubelet with the Secret the Deployment names, which no container sees.
# judge_holdings <pod spec as JSON>: one `problem:` line per credential the pod holds beyond those.
judge_holdings() {
  jq --raw-output 'def its_own: IN("postgres", "board", "object-store");
    [(.volumes[] | . as $volume
       | (select(.secret != null and (.secret.secretName | its_own | not)) | "volume \(.name) mounts the Secret \(.secret.secretName)"),
         ((.projected.sources // [])[] | select(.secret.name | its_own | not)
           | "volume \($volume.name) projects \(.secret.name // (keys | join(",")))")),
     ((.containers + .initContainers)[] | (.env // [])[] | select(.valueFrom) | "env \(.name)"),
     ((.containers + .initContainers)[] | select(.envFrom) | "envFrom \(.name)"),
     (select(.automountServiceAccountToken != false) | "automountServiceAccountToken")] | .[] | "problem: \(.)"' <<<"$1"
}
spec="$(jq '.items[0].spec' <<<"$pod_json")"
holdings="$(judge_holdings "$spec")"
[ -z "$holdings" ] || fail "board's pod holds a credential beyond its own: ${holdings//problem: /}"
echo "board's pod mounts no service-account token and reads no Secret but its Postgres' password file, its own sign-in secrets and its bucket's key"
# The judgement is red on the running pod's spec changed to hold one credential more.
# expect_held <expected text> <description> <jq change of the spec>
expect_held() { expect_problem "$1" "$2" judge_holdings "$(jq "$3" <<<"$spec")"; }
into_projected_volume='(.volumes[] | select(.projected) | .projected.sources) +='
expect_held "projects serviceAccountToken" "a service-account token in the projected volume" \
  "$into_projected_volume [{serviceAccountToken: {path: \"token\"}}]"
expect_held "mounts the Secret ghcr-pull" "the forge credential mounted directly" \
  '.volumes += [{name: "forge", secret: {secretName: "ghcr-pull"}}]'
expect_held "projects object-store-backup" "a foreign Secret inside the projected volume" \
  "$into_projected_volume [{secret: {name: \"object-store-backup\"}}]"
