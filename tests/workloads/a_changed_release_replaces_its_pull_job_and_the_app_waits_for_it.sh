#!/usr/bin/env bash
# Usage: CANDIDATE_REVISION=<sha> CANDIDATE_BRANCH=<branch> CANDIDATE_SOURCE_URL=<url> PLATFORM_SECRETS_SOURCE_URL=<url> RUNNER_TEMP=<dir> \
#   tests/workloads/a_changed_release_replaces_its_pull_job_and_the_app_waits_for_it.sh <app>...
# Run after the candidate was reconciled and served by tests/flux/serve_the_candidate_commit.sh, and last of its part: it
# leaves each named app on a release that may not start. For each app, whose pull layer is apps/<app>/pull and whose
# release at apps/<app>/release holds one image, it commits a child of the candidate
# whose release reference differs, serves it as the candidate branch and reconciles it. A Job's template is immutable, so
# the pull layer applies the new reference only if Flux re-creates the Job: the cell waits for the pull layer to apply the
# new commit, requires the Job to be a new object, and then judges the new state with the cell of the first release. The
# new reference is the app's previous release, the latest tag and digest that the history of apps/<app> removed and the
# release no longer holds, so its digest is another valid image that the node has not pulled and the Job takes its time.
# The app's layer is not waited for: a previous release may need a setting the current manifest no longer sets, so its
# pods never turn ready and the layer never records the commit. The order is judged from the objects the layer creates,
# which the cell of the first release reads until the app's pods report the new reference. The apps are named by the
# caller, since the previous release of each is a pull the part must have room for: songmaker's four images differ in
# digest, and its history holds its releases inline, so its Job is replaced by the same base and the same Flux
# re-creation that presentator's run proves, and its changed release is proven on the PC.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
cells="$(dirname "${BASH_SOURCE[0]}")"
served="$RUNNER_TEMP/candidate-source/repository.git"
transition="$RUNNER_TEMP/release-transition"

apps=("$@")
[ "${#apps[@]}" -gt 0 ] || fail "no app is named"
for app in "${apps[@]}"; do
  [ -d "apps/$app/pull" ] || fail "the directory apps/$app/pull does not exist"
done

# namespace and uid of the Job pull of each named app, one line each.
job_uids() {
  local app
  for app in "${apps[@]}"; do
    kubectl --namespace "$(kubectl kustomize "apps/$app/pull" | yq 'select(.kind == "Job") | .metadata.namespace')" \
      get job pull -o jsonpath='{.metadata.namespace}{" "}{.metadata.uid}{"\n"}'
  done | sort
}
jobs_before="$(job_uids)"
[ -n "$jobs_before" ] || fail "no Job pull exists before the release changes"

git worktree add --quiet --detach "$transition" "$CANDIDATE_REVISION"
trap 'git worktree remove --force "$transition"' EXIT
for app in "${apps[@]}"; do
  release="$transition/apps/$app/release/kustomization.yaml"
  [ -f "$release" ] || fail "the pull layer of $app has no release at apps/$app/release/kustomization.yaml"
  image_count="$(yq '.images | length' "$release")"
  [ "$image_count" -eq 1 ] || fail "the release of $app holds $image_count images, not one"
  current_tag="$(yq '.images[].newTag' "$release")"
  current_digest="$(yq '.images[].digest' "$release")"
  # "<tag> <digest>" of each release removed from apps/<app>, newest first, whichever file held it.
  previous="$(git -C "$transition" log -p -U0 --format= "$CANDIDATE_REVISION" -- "apps/$app" |
    awk '/^-[[:space:]]+newTag: /{tag=$3} /^-[[:space:]]+digest: sha256:/{print tag, $3}' |
    { grep -v -F " $current_digest" || true; } | sed -n 1p)"
  [ -n "$previous" ] || fail "the history of apps/$app holds no release with another digest than $current_digest"
  NEW_TAG="${previous% *}" NEW_DIGEST="${previous#* }" yq --inplace '.images[].newTag = strenv(NEW_TAG) | .images[].digest = strenv(NEW_DIGEST)' "$release"
  echo "the release of $app moves from $current_tag@$current_digest to ${previous% *}@${previous#* }"
done
git -C "$transition" -c user.name="release transition" -c user.email="release-transition@invalid" \
  commit --quiet --no-verify --all --message="Change the release reference of every pull layer's app"
new_revision="$(git -C "$transition" rev-parse HEAD)"
git push --quiet "$served" "${new_revision}:refs/heads/${CANDIDATE_BRANCH}"
echo "the candidate branch serves $new_revision, a child of $CANDIDATE_REVISION"

scratch="$(mktemp -d)"
RUNNER_TEMP="$scratch" CANDIDATE_REVISION="$new_revision" "$cells/../flux/reconcile_the_candidate_tree.sh" >/dev/null
flux reconcile kustomization flux-system --with-source --timeout=5m

pull_layer_applied() {
  [ "$(kubectl --namespace flux-system get kustomization "$1-pull" \
    -o jsonpath='{.status.lastAppliedRevision}{" "}{.status.conditions[?(@.type=="Ready")].status}')" = "${CANDIDATE_BRANCH}@sha1:${new_revision} True" ]
}
for app in "${apps[@]}"; do
  until_true 300 "the Kustomization $app-pull applied $new_revision" pull_layer_applied "$app"
  echo "the Kustomization $app-pull applied $new_revision"
done

jobs_after="$(job_uids)"
while read -r namespace uid; do
  [[ $'\n'"$jobs_after"$'\n' != *$'\n'"$namespace $uid"$'\n'* ]] || fail "the Job $namespace/pull is the object it was before the release changed"
  echo "the Job $namespace/pull of $uid was replaced"
done <<<"$jobs_before"

# The cell of the first release fails while the app's template still holds the old reference or its new pods have not
# pulled the new one; what it reads about the order never changes once it exists, so the last failure stays visible.
deadline=$((SECONDS + 300))
until judgement="$(CANDIDATE_REVISION="$new_revision" "$cells/pull_layers_finish_before_their_app_rolls.sh" 2>&1)"; do
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "$judgement"
    fail "within the time: the pods of every app run the new release and the Jobs completed before their ReplicaSets"
  fi
  sleep 5
done
echo "$judgement"
