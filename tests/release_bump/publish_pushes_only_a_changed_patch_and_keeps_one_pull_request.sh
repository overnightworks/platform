#!/usr/bin/env bash
# Drive scripts/release_bump_compute.sh and scripts/release_bump_publish.sh against a fixture platform remote and a
# fake gh: the first bump pushes release/hopin and opens one pull request; the same bump again pushes nothing; a newer
# release moves the branch and edits that pull request; a branch that conflicts with main is pushed again; a release
# that main runs closes the open pull request; an unfinished release changes nothing and calls no gh. A closed, unmerged
# pull request whose title holds the release holds it, neither pushed nor opened again, until it is reopened or a newer
# release comes; a merged one, one for another release and a fork's hold nothing, and a fork's open pull request from the
# same branch name is neither edited nor closed.
# Usage: mise exec -- tests/release_bump/publish_pushes_only_a_changed_patch_and_keeps_one_pull_request.sh
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

image=ghcr.io/overnightworks/hopin
output="${work}/output"
platform="file://${work}/remote/overnightworks/platform"

# bump <version>: compute and publish in the checkout.
bump() {
  (cd "${checkout}" && "${repository_root}/scripts/release_bump_compute.sh" hopin "${output}" "$@" &&
    "${repository_root}/scripts/release_bump_publish.sh" hopin "${output}") 2>&1
}
# release_and_bump <version> [change]: the app releases <version>, the registry holds it (unless registered=no), and the
# bump runs; the output is in $log.
release_and_bump() {
  app_release "$@"
  [ "${registered:-yes}" = no ] || registry_add "${image}" "$1"
  log="$(bump)"
}
branch_tip() { git ls-remote "${platform}" refs/heads/release/hopin | cut -f1; }
branch_version() { git --git-dir="${work}/remote/overnightworks/platform" show release/hopin:apps/hopin/release/kustomization.yaml | yq '.images[0].newTag'; }

release_and_bump 2026.11.24.1 text || fail "the first bump failed: ${log}"
[ "$(branch_version)" = 2026.11.24.1 ] || fail "release/hopin does not run 2026.11.24.1"
[ "$(git ls-remote "${platform}" refs/heads/release/hopin | wc -l)" -eq 1 ] || fail "release/hopin is not one branch"
[ "$(git --git-dir="${work}/remote/overnightworks/platform" rev-list --count main..release/hopin)" -eq 1 ] || fail "the branch is not one commit on main"
[ "$(calls "${work}/gh-calls" 'pr create')" -eq 1 ] || fail "the first bump did not open one pull request: $(cat "${work}/gh-calls")"
grep -q 'pr create --base main --head release/hopin --title hopin runs release 2026.11.24.1 --body-file' "${work}/gh-calls" || fail "the pull request has another title or head"
echo "a first bump pushes the branch and opens one pull request"

tip="$(branch_tip)"
log="$(bump)" || fail "the repeated bump failed: ${log}"
[ "$(branch_tip)" = "${tip}" ] || fail "an identical second run pushed the branch again"
[ "$(calls "${work}/gh-calls" 'pr create')" -eq 1 ] || fail "an identical second run opened another pull request"
grep -q 'nothing is pushed' <<<"${log}" || fail "the second run did not say it pushed nothing: ${log}"
echo "the same bump again pushes nothing and keeps the pull request"

release_and_bump 2026.11.25.1 || fail "the newer bump failed: ${log}"
[ "$(branch_tip)" != "${tip}" ] && [ "$(branch_version)" = 2026.11.25.1 ] || fail "a newer release did not move the branch"
[ "$(calls "${work}/gh-calls" 'pr create')" -eq 1 ] || fail "a newer release opened a second pull request"
grep -q 'pr edit 1 --title hopin runs release 2026.11.25.1' "${work}/gh-calls" || fail "a newer release did not edit the pull request"
echo "a newer release moves the branch and edits the one pull request"

# bump_over_body <label> <version> <seeded body> <expected body>: the open pull request's body is seeded, a newer release
# bumps over it, and the body is then exactly the expected one, RELEASE standing for the Release line the bump computed.
bump_over_body() {
  local label="$1" version="$2" seeded="$3" expected="$4"
  printf '%s\n' "${seeded}" >"${gh_state}/body"
  release_and_bump "${version}" || fail "${label}: the bump failed: ${log}"
  printf '%s\n' "${expected//RELEASE/$(cat "${output}/body")}" | cmp -s - "${gh_state}/body" ||
    fail "${label}: the body is not the expected one: $(cat "${gh_state}/body")"
  echo "a newer release keeps the lines of the pull request's body it did not write, in order, and adds no blank line (${label})"
}
bump_over_body "its Release line first" 2026.11.25.2 \
  $'Release: https://example.org/old\nWork-Item: #7\nCloses #7' $'RELEASE\nWork-Item: #7\nCloses #7'
bump_over_body "no Release line" 2026.11.25.3 \
  $'Work-Item: #7\nCloses #7' $'RELEASE\nWork-Item: #7\nCloses #7'
landed_version=2026.11.25.4
bump_over_body "its Release line in the middle" "${landed_version}" \
  $'Work-Item: #7\nRelease: https://example.org/old\nCloses #7' $'Work-Item: #7\nRELEASE\nCloses #7'

# Main runs the older release a caller names: the open pull request proposes a newer one and stays.
tip="$(branch_tip)"
log="$(bump "${main_version}")" || fail "the bump of the release main runs failed: ${log}"
[ "$(calls "${work}/gh-calls" 'pr close')" -eq 0 ] && [ -n "$(own_open_pulls hopin)" ] && [ "$(branch_tip)" = "${tip}" ] ||
  fail "a pull request that proposes a newer release than main runs was closed: ${log}"
echo "a pull request that proposes a newer release stays open"

# main changes the line below the Component's tag and digest, so the branch conflicts with it while its own patch stays.
tip="$(branch_tip)"
clone_main "${work}/mover"
sed -i 's/^configurations:/configurations: # moved/' "${work}/mover/apps/hopin/release/kustomization.yaml"
git -C "${work}/mover" -c user.name=fixture -c user.email=fixture@example.org commit --quiet --all --message "main moves"
git -C "${work}/mover" push --quiet origin main
log="$(bump)" || fail "the bump against a moved main failed: ${log}"
[ "$(branch_tip)" != "${tip}" ] || fail "a branch that conflicts with main was not pushed again"
grep -q 'since it conflicts with main' <<<"${log}" || fail "the push did not name the conflict: ${log}"
git --git-dir="${work}/remote/overnightworks/platform" merge-tree --write-tree --quiet main release/hopin >/dev/null || fail "the pushed branch still conflicts with main"
echo "a branch that conflicts with main is pushed again"

# main runs the release once the branch lands; the pull request closes.
git --git-dir="${work}/remote/overnightworks/platform" update-ref refs/heads/main "$(branch_tip)"
log="$(bump)" || fail "the bump after the landing failed: ${log}"
[ "$(calls "${work}/gh-calls" 'pr close 1')" -eq 1 ] || fail "the overtaken pull request was not closed"
grep -qF "pr close 1 --delete-branch --comment main runs release ${landed_version}, so" "${work}/gh-calls" ||
  fail "the closing comment does not name the release main runs: $(grep 'pr close' "${work}/gh-calls")"
[ -z "$(own_open_pulls hopin)" ] || fail "a pull request is still open after main runs the release"
echo "a release that main runs closes the open pull request"

# An unfinished release changes nothing: no gh call, no push.
tip="$(branch_tip)"
: >"${work}/gh-calls"
registered=no release_and_bump 2026.11.26.1 || fail "the bump of an unfinished release failed: ${log}"
[ ! -s "${work}/gh-calls" ] && [ "$(branch_tip)" = "${tip}" ] || fail "an unfinished release called gh or pushed"
echo "an unfinished release changes nothing"

# The steps accept a relative output directory, which the compute step's own tree does not move.
registry_add "${image}" 2026.11.26.1
(cd "${checkout}" && "${repository_root}/scripts/release_bump_compute.sh" hopin relative-output &&
  "${repository_root}/scripts/release_bump_publish.sh" hopin relative-output) >"${work}/relative.log" 2>&1 ||
  fail "the steps failed with a relative output directory: $(cat "${work}/relative.log")"
[ "$(branch_version)" = 2026.11.26.1 ] && [ "$(calls "${work}/gh-calls" 'pr create')" -eq 1 ] ||
  fail "the steps did not publish through a relative output directory: $(cat "${work}/relative.log")"
echo "the steps accept a relative output directory"

# new_release: the app releases the next version of this day, which $version then names.
releases=0
new_release() {
  version="2026.11.27.$((++releases))"
  app_release "${version}"
  registry_add "${image}" "${version}"
}
# only_pull_request <state> <title> <from a fork>: gh then knows this one, number 10, and RELEASE in the title is $version.
only_pull_request() {
  echo '[]' >"${gh_state}/pulls.json"
  seed_pull_request 10 hopin "$1" "${2//RELEASE/${version}}" "$3"
  : >"${work}/gh-calls"
}
# expect_held <label>: the bump of $version neither pushes nor opens or edits a pull request and names number 10.
expect_held() {
  tip="$(branch_tip)"
  log="$(bump)" || fail "$1: the bump failed: ${log}"
  [ "$(branch_tip)" = "${tip}" ] && [ "$(calls "${work}/gh-calls" 'pr create')" -eq 0 ] && [ "$(calls "${work}/gh-calls" 'pr edit')" -eq 0 ] ||
    fail "$1: the held release was published: ${log}"
  [ "$(grep -c 'pull request 10 ' <<<"${log}")" -eq 1 ] || fail "$1: no one line names the pull request that holds: ${log}"
  echo "a closed pull request holds its release ($1)"
}
# expect_opened <label>: the bump of $version pushes it and opens a pull request of its own.
expect_opened() {
  log="$(bump)" || fail "$1: the bump failed: ${log}"
  [ "$(branch_version)" = "${version}" ] && [ "$(calls "${work}/gh-calls" 'pr create')" -eq 1 ] &&
    [ "$(own_open_pulls hopin)" = "hopin runs release ${version}" ] || fail "$1: the release was not opened: ${log}"
  echo "a pull request that holds nothing leaves the release to open ($1)"
}

new_release
only_pull_request CLOSED 'hopin runs release RELEASE' false
expect_held "closed and unmerged"
only_pull_request CLOSED 'hold RELEASE: needs an ordinary lane' false
expect_held "its title edited around the version"
# Newer closed pull requests of a fork's branch of the same name do not push the one that holds out of the lookup.
for ((number = 11; number <= 45; number++)); do
  seed_pull_request "${number}" hopin CLOSED "hopin runs release ${version}" true
done
expect_held "behind many of a fork"

new_release
only_pull_request MERGED 'hopin runs release RELEASE' false
expect_opened "merged"
new_release
only_pull_request CLOSED 'hopin runs release RELEASE0' false
expect_opened "closed for another release"
new_release
only_pull_request CLOSED 'hopin runs release RELEASE' true
expect_opened "closed, of a fork"

new_release
only_pull_request CLOSED 'hopin runs release RELEASE' false
expect_held "before a newer release"
new_release
log="$(bump)" || fail "the release after a held one failed: ${log}"
[ "$(own_open_pulls hopin)" = "hopin runs release ${version}" ] && [ "$(branch_version)" = "${version}" ] ||
  fail "a release newer than the held one was not opened: ${log}"
echo "a newer release than the held one opens again"

new_release
only_pull_request OPEN 'hopin runs release RELEASE' false
log="$(bump)" || fail "the bump of a reopened pull request failed: ${log}"
[ "$(branch_version)" = "${version}" ] && [ "$(calls "${work}/gh-calls" 'pr edit 10 ')" -eq 1 ] && [ "$(calls "${work}/gh-calls" 'pr create')" -eq 0 ] ||
  fail "a reopened pull request was not updated: ${log}"
echo "a reopened pull request is updated, so reopening lifts the hold"

new_release
only_pull_request OPEN 'a fork proposes something' true
log="$(bump)" || fail "the bump beside a fork's pull request failed: ${log}"
[ "$(own_open_pulls hopin)" = "hopin runs release ${version}" ] && [ "$(calls "${work}/gh-calls" 'pr edit 10 ')" -eq 0 ] ||
  fail "the bump did not open its own pull request beside a fork's: ${log}"
git --git-dir="${work}/remote/overnightworks/platform" update-ref refs/heads/main "$(branch_tip)"
log="$(bump)" || fail "the bump after the landing beside a fork's pull request failed: ${log}"
[ "$(calls "${work}/gh-calls" 'pr close 11 ')" -eq 1 ] && [ "$(calls "${work}/gh-calls" 'pr close 10 ')" -eq 0 ] ||
  fail "a fork's pull request was closed or its own was not: ${log}"
echo "a fork's open pull request from the same branch name is neither edited nor closed"
