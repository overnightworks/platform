#!/usr/bin/env bash
# Publish what scripts/release_bump_compute.sh wrote for one app, with git, gh and yq only: for a bump, push
# release/<app> only when its patch differs from the open branch's or that branch conflicts with main, then open or edit
# the branch's one pull request; for an outcome current, close the open pull request when main runs the release the
# branch proposes or a newer one, and leave one that proposes a newer release open; for waiting, change nothing. A
# closed, unmerged pull request of the branch whose title holds the bump's version holds that version: while none is
# open, nothing is pushed or opened until it is reopened or a newer release comes. Run it in a checkout of platform
# whose origin is platform on GitHub, with the credential of the caller.
# Usage: scripts/release_bump_publish.sh <app> <output directory of the compute step>
set -Eeuo pipefail
trap 'echo "release_bump_publish: line ${LINENO} failed: ${BASH_COMMAND}" >&2; exit 2' ERR

[ "$#" -eq 2 ] || { echo "usage: release_bump_publish.sh <app> <output directory>" >&2; exit 2; }
app="$1" output="$2"
branch="release/${app}"
[ -f "${output}/outcome" ] || { echo "release_bump_publish: ${output} holds no outcome of the compute step" >&2; exit 2; }
output="$(cd "${output}" && pwd)"
outcome="$(cat "${output}/outcome")"

[ "${outcome}" != waiting ] || { echo "release_bump: ${app}: the release is not finished, so nothing changes"; exit 0; }
[ "${outcome}" = bump ] || [ "${outcome}" = current ] || { echo "release_bump_publish: the outcome '${outcome}' is unknown" >&2; exit 2; }

workspace="$(mktemp -d)"
candidate_tree="${workspace}/candidate"
cleanup() {
  git worktree remove --force "${candidate_tree}" 2>/dev/null || true
  rm -rf "${workspace}"
}
trap cleanup EXIT

# patch_id <base> <tip>: the identity of the lines the tip changes against the base, whatever their context.
patch_id() { git diff -U0 --binary "$1" "$2" | git patch-id --stable | cut -d' ' -f1; }

GIT_TERMINAL_PROMPT=0 git fetch --quiet --no-tags origin main
remote_tip=""
listing=0
GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code --heads origin "${branch}" >"${workspace}/head" || listing=$?
case "${listing}" in
  0)
    GIT_TERMINAL_PROMPT=0 git fetch --quiet --no-tags origin "+refs/heads/${branch}:refs/remotes/origin/${branch}"
    remote_tip="$(git rev-parse "refs/remotes/origin/${branch}")"
    ;;
  2) ;; # no such branch
  *) echo "release_bump_publish: listing ${branch} of origin failed" >&2; exit 2 ;;
esac

# own_pull_requests <state> <jq filter>: the filter over the branch's pull requests of this repository alone, since
# --head also matches a fork's branch of the same name. The limit keeps a fork's many from pushing this repository's out.
own_pull_requests() {
  gh pr list --head "${branch}" --state "$1" --limit 1000 --json number,state,title,isCrossRepository \
    --jq "[.[] | select(.isCrossRepository | not)] | $2"
}
number="$(own_pull_requests open '.[0].number // empty')"

if [ "${outcome}" = current ]; then
  main_version="$(cat "${output}/version")"
  if [ -z "${number}" ]; then
    echo "release_bump: ${app}: main runs the release and no pull request is open"
    exit 0
  fi
  # Main runs the release the caller named, which may be older than the one the open branch proposes.
  git show "${remote_tip}:apps/${app}/release/kustomization.yaml" >"${workspace}/proposed.yaml"
  scripts_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  proposed_version="$("${scripts_directory}/release_bump_component_version.sh" "${workspace}/proposed.yaml")"
  if [ "$(printf '%s\n%s\n' "${proposed_version}" "${main_version}" | "${scripts_directory}/release_bump_newest.sh")" != "${main_version}" ]; then
    echo "release_bump: ${app}: pull request ${number} proposes ${proposed_version}, newer than ${main_version} which main runs, so it stays open"
    exit 0
  fi
  gh pr close "${number}" --delete-branch --comment "main runs release ${main_version}, so this pull request is overtaken."
  echo "release_bump: ${app}: closed pull request ${number}, since main runs the release"
  exit 0
fi

if [ -z "${number}" ]; then
  # --state closed lists the merged ones too, which hold nothing.
  closed="$(own_pull_requests closed '.[] | select(.state == "CLOSED") | "pull request \(.number) is closed: \(.title)"')"
  version="$(cat "${output}/version")"
  held="$(grep -m 1 -wF -- "${version}" <<<"${closed}" || true)"
  if [ -n "${held}" ]; then
    echo "release_bump: ${app}: ${held%%:*} and holds release ${version}, so nothing is published"
    exit 0
  fi
fi

git worktree add --quiet --detach "${candidate_tree}" origin/main
git -C "${candidate_tree}" apply --index "${output}/patch"
git -C "${candidate_tree}" -c user.name=release-bump -c user.email=release-bump@users.noreply.github.com \
  commit --quiet --file "${output}/title"
candidate="$(git -C "${candidate_tree}" rev-parse HEAD)"

reason=""
if [ -z "${remote_tip}" ]; then
  reason="the branch does not exist"
elif [ "$(patch_id origin/main "${candidate}")" != "$(patch_id "$(git merge-base origin/main "${remote_tip}")" "${remote_tip}")" ]; then
  reason="its patch differs"
elif ! git merge-tree --write-tree --quiet origin/main "${remote_tip}" >/dev/null; then
  reason="it conflicts with main"
fi
if [ -n "${reason}" ]; then
  git push --quiet --force-with-lease="refs/heads/${branch}:${remote_tip}" origin "${candidate}:refs/heads/${branch}"
  echo "release_bump: ${app}: pushed ${branch}, since ${reason}"
else
  echo "release_bump: ${app}: ${branch} holds this patch and merges into main, so nothing is pushed"
fi

if [ -n "${number}" ]; then
  # Only the Release line is this script's: the other lines of the open pull request's body stay as they are, in order.
  release_line="$(cat "${output}/body")"
  # The command substitution drops the newline jq adds after the body, so the body does not grow by a line per run.
  current_body="$(gh pr view "${number}" --json body --jq .body)"
  {
    grep -q '^Release: ' <<<"${current_body}" || printf '%s\n' "${release_line}"
    [ -z "${current_body}" ] || printf '%s\n' "${current_body}" |
      release="${release_line}" awk '/^Release: / { if (!written) print ENVIRON["release"]; written = 1; next } { print }'
  } >"${workspace}/body"
  gh pr edit "${number}" --title "$(cat "${output}/title")" --body-file "${workspace}/body"
  echo "release_bump: ${app}: edited pull request ${number}"
else
  gh pr create --base main --head "${branch}" --title "$(cat "${output}/title")" --body-file "${output}/body"
fi
