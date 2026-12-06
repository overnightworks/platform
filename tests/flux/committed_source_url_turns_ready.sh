#!/usr/bin/env bash
set -euo pipefail
# The job's root reads the repository the job serves, so the url and branch the PC's root commits are judged and then
# fetched here by a throwaway GitRepository under the candidate's source-controller, and deleted on every exit.
# Needs GITHUB_SERVER_URL, GITHUB_REPOSITORY, GITHUB_REPOSITORY_OWNER and DEFAULT_BRANCH.
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
source_name="committed-source"
remove_source() {
  local cell_status=$?
  delete_object -n flux-system delete gitrepository "$source_name" --ignore-not-found
  end_deletions "$cell_status"
}
trap remove_source EXIT

# The PC applies the build of clusters/pc/flux-system: one GitRepository of this repository on its default branch and the
# one root Kustomization of gotk-sync.yaml, which no patch of the build changes.
root_directory=clusters/pc/flux-system
build="$(kubectl kustomize "$root_directory")"
one_object() {
  local kind="$1" objects
  objects="$(yq --output-format json --indent 0 --no-doc "select(.kind == \"$kind\")" <<<"$2")"
  [ "$(wc -l <<<"$objects")" -eq 1 ] && [ -n "$objects" ] || fail "$3 holds not exactly one $kind"
  echo "$objects"
}
committed_source="$(one_object GitRepository "$build" "the build of $root_directory")"
url="$(yq '.spec.url' <<<"$committed_source")"
branch="$(yq '.spec.ref.branch' <<<"$committed_source")"
[ "$url" = "$GITHUB_SERVER_URL/$GITHUB_REPOSITORY" ] || fail "the committed root's source reads $url, not $GITHUB_SERVER_URL/$GITHUB_REPOSITORY"
[ "$(yq --output-format json --indent 0 '.spec.ref' <<<"$committed_source")" = "{\"branch\":\"$DEFAULT_BRANCH\"}" ] ||
  fail "the committed root's source reads $(yq --output-format json --indent 0 '.spec.ref' <<<"$committed_source"), not the branch $DEFAULT_BRANCH alone"
sorted_object() { yq --output-format json --indent 0 'sort_keys(..)' <<<"$1"; }
[ "$(sorted_object "$(one_object Kustomization "$build" "the build of $root_directory")")" = \
  "$(sorted_object "$(one_object Kustomization "$(cat "$root_directory/gotk-sync.yaml")" "$root_directory/gotk-sync.yaml")")" ] ||
  fail "the root Kustomization of the build of $root_directory differs from the one of $root_directory/gotk-sync.yaml"
echo "the build of $root_directory holds one GitRepository at $url on $branch alone and the one root of gotk-sync.yaml"
# The PC's platform-secrets is a private repository of the owner on the server's host, which CI holds no key for.
secrets_source="$(one_object GitRepository "$(cat clusters/pc/secrets.yaml)" clusters/pc/secrets.yaml)"
secrets_url="$(yq '.spec.url' <<<"$secrets_source")"
secrets_host="${GITHUB_SERVER_URL#*://}"
secrets_url_pattern="^(https://|ssh://git@)${secrets_host//./\\.}/${GITHUB_REPOSITORY_OWNER}/platform-secrets(\\.git)?\$"
[ "$(yq '.metadata.name' <<<"$secrets_source")" = platform-secrets ] && [[ $secrets_url =~ $secrets_url_pattern ]] ||
  fail "clusters/pc/secrets.yaml holds a GitRepository that is no platform-secrets of ${GITHUB_REPOSITORY_OWNER} on $secrets_host: $secrets_url"
echo "clusters/pc/secrets.yaml holds the one GitRepository platform-secrets at $secrets_url"
source_manifest="$(cat <<'YAML'
apiVersion: source.toolkit.fluxcd.io/v1
kind: GitRepository
metadata:
  name: @NAME@
  namespace: flux-system
spec:
  interval: 1m0s
  url: @URL@
  ref:
    branch: @BRANCH@
YAML
)"
source_manifest="${source_manifest//@NAME@/${source_name}}"
source_manifest="${source_manifest//@URL@/${url}}"
source_manifest="${source_manifest//@BRANCH@/${branch}}"
printf '%s\n' "$source_manifest" | kubectl apply --server-side -f -
kubectl -n flux-system wait "gitrepository/$source_name" --for=condition=Ready --timeout=3m ||
  { kubectl -n flux-system get "gitrepository/$source_name" -o yaml; fail "a GitRepository at the committed $url on $branch does not turn Ready"; }
echo "a GitRepository at the committed $url on $branch is Ready under the candidate's source-controller"
