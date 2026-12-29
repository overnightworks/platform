#!/usr/bin/env bash
# The command behind `mise run github:check`, which the PC runs daily: plans the GitHub settings through
# scripts/apply_opentofu.sh, never with --apply, and opens one item on platform's board when a second plan, after a pause,
# ends other than 0 too. The item names the exit code, the command that shows the difference and the runbook, and nothing
# the plan printed, since the board is public. Before each plan it refuses a checkout whose HEAD is no commit of
# origin/main or whose src/opentofu differs from HEAD, ignored files included, since tofu reads those too: the operator's
# login plans only what landed.
# Exit 0 when a plan ends 0 or the item is open; 1 on a refused checkout, or when the board cannot be read or written,
# which is how GitHub or the gh login out of reach ends.
set -euo pipefail

# Outlasts an apply under way, and lets the one that follows a landing run first.
repeat_pause_seconds=600
board_timeout_seconds=20
item_title="The GitHub settings differ from their declaration, or their plan fails"

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=board_item.sh
source "${repository_root}/scripts/board_item.sh"

fail() {
  echo "github:check: $1" >&2
  exit 1
}

# plan_settings: sets plan_status to the exit of one plan of a checkout that holds only what landed.
plan_settings() {
  local changes
  git -C "${repository_root}" merge-base --is-ancestor HEAD origin/main ||
    fail "HEAD is no commit of origin/main; nothing was planned"
  changes="$(git -C "${repository_root}" status --porcelain --untracked-files=all --ignored=matching -- src/opentofu)" ||
    fail "git could not read the checkout; nothing was planned"
  [ -z "${changes}" ] || fail "src/opentofu differs from HEAD; nothing was planned"
  plan_status=0
  "${repository_root}/scripts/apply_opentofu.sh" github || plan_status=$?
}

item_body() {
  cat <<BODY
The PC's daily check of the GitHub settings against \`src/opentofu/github\` did not end 0 in either of its two plans.

Exit code: ${plan_status}
See the difference: \`scripts/apply_opentofu.sh github\`
Runbook: docs/runbooks/apply-github-settings.md
BODY
}

plan_settings
if [ "${plan_status}" -eq 0 ]; then
  echo "github:check: the settings match their declaration"
  exit 0
fi
echo "github:check: the plan ended with exit ${plan_status}; planning again in ${repeat_pause_seconds} seconds"
sleep "${repeat_pause_seconds}"
plan_settings
if [ "${plan_status}" -eq 0 ]; then
  echo "github:check: the second plan ended 0, so the settings match their declaration"
  exit 0
fi

state="$(board_item_state "${platform_board_repository}" "${item_title}" "${board_timeout_seconds}")" ||
  fail "the lookup of the item at ${platform_board_repository} failed (gh exit $?)"
case "${state}" in
  open) echo "github:check: the plan ended with exit ${plan_status} again; the item exists" ;;
  none)
    url="$(item_body | create_board_item "${platform_board_repository}" "${item_title}" "${board_timeout_seconds}")" ||
      fail "the item could not be opened (gh exit $?)"
    echo "github:check: the plan ended with exit ${plan_status} again; item opened ${url}"
    ;;
  *) fail "gh's listing of ${platform_board_repository} is no JSON" ;;
esac
