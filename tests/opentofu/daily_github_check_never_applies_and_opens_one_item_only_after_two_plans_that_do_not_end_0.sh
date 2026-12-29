#!/usr/bin/env bash
# Spec: GH-10, GH-11, GH-12, GH-13, GH-14, GH-15, GH-16.
# Drive scripts/github_check.sh in a checkout of its own against a fake scripts/apply_opentofu.sh, gh, aco and sleep: it
# plans and never applies, opens nothing when a plan ends 0, opens one item on platform's board when a second plan after a
# pause ends other than 0 too, names the exit code, the command and the runbook and nothing of the plan, opens none while
# one of the title is open, refuses a HEAD off origin/main or a changed src/opentofu before any plan, and ends 1 without an
# item when the board cannot be reached.
# Usage: tests/opentofu/daily_github_check_never_applies_and_opens_one_item_only_after_two_plans_that_do_not_end_0.sh
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
real_yq="$(cd "${repository_root}" && mise which yq)"
world="$(mktemp -d)"
trap 'rm -rf "$world"' EXIT
state="$world/state"
checkout="$world/checkout"
fake_bin="$world/bin"
mkdir "$fake_bin" "$world/home"
ln -s "$real_yq" "$fake_bin/yq"
planted_repository=planted-private-repository
planted_setting=planted-setting-value

# The fake plan ends with the next status of plan.statuses and prints a plan that names a repository and a setting.
cat >"$fake_bin/apply_opentofu.sh" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STATE/plan.argv"
echo plan >>"$STATE/calls"
status="$(head -n 1 "$STATE/plan.statuses")"
sed -i 1d "$STATE/plan.statuses"
echo "~ github_repository.managed[\"$PLANTED_REPOSITORY\"] description = \"$PLANTED_SETTING\""
exit "${status:?the case names no status for this plan}"
FAKE
cat >"$fake_bin/gh" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STATE/gh.argv"
echo "gh $1 $2" >>"$STATE/calls"
[ ! -e "$STATE/gh.$2.fails" ] && [ ! -e "$STATE/gh.fails" ] || { echo "fake gh: the forge is unreachable" >&2; exit 1; }
case "$1 $2" in
  "issue list") cat "$STATE/open_items.json" ;;
  "issue create")
    while [ "$#" -gt 1 ] && [ "$1" != --title ]; do shift; done
    cat >"$STATE/item.body"
    TITLE="$2" yq -i -p json -o json -I0 '. += [{"title": strenv(TITLE)}]' "$STATE/open_items.json"
    echo https://github.com/overnightworks/platform/issues/1 ;;
  *) echo "fake gh: unexpected $*" >&2; exit 2 ;;
esac
FAKE
# The check opens an issue of its own and never an operator's step, so aco is never asked.
cat >"$fake_bin/aco" <<'FAKE'
#!/usr/bin/env bash
echo aco >>"$STATE/calls"
exit 9
FAKE
# The pause is recorded and not waited out; a case may change the checkout while it lasts.
cat >"$fake_bin/sleep" <<'FAKE'
#!/usr/bin/env bash
echo "sleep $*" >>"$STATE/calls"
[ ! -e "$STATE/during_the_pause" ] || bash "$STATE/during_the_pause"
FAKE
chmod +x "$fake_bin"/*

# fresh_world <plan status>...: a clean checkout whose HEAD is its origin/main, holding the script under test beside the
# fake plan, no open item and a gh that works.
fresh_world() {
  rm -rf "$state" "$checkout"
  mkdir -p "$state" "$checkout/scripts" "$checkout/src/opentofu/github"
  cp "$repository_root/scripts/github_check.sh" "$repository_root/scripts/board_item.sh" "$checkout/scripts/"
  cp "$fake_bin/apply_opentofu.sh" "$checkout/scripts/"
  echo declared >"$checkout/src/opentofu/github/main.tf"
  echo ignored.auto.tfvars >"$checkout/.gitignore"
  git -C "$checkout" init --quiet --initial-branch=main
  commit_all first
  : >"$state/calls"
  : >"$state/plan.argv"
  echo '[]' >"$state/open_items.json"
  plans_end "$@"
}
# commit_all <message>: commits the checkout and moves origin/main to it, as a landing the PC has pulled.
commit_all() {
  git -C "$checkout" add --all
  git -C "$checkout" -c core.hooksPath=/dev/null -c user.name=test -c user.email=test@example.invalid commit --quiet --allow-empty --message "$1"
  git -C "$checkout" update-ref refs/remotes/origin/main HEAD
}
plans_end() { printf '%s\n' "$@" >"$state/plan.statuses"; }

# run_check: runs the script with the fakes as its only tools beside the system's; sets run_status and run_output, and
# proves that no plan was asked to apply.
run_check() {
  run_status=0
  run_output="$(env -i "PATH=$fake_bin:/usr/bin:/bin" "HOME=$world/home" "STATE=$state" "PLANTED_REPOSITORY=$planted_repository" \
    "PLANTED_SETTING=$planted_setting" bash "$checkout/scripts/github_check.sh" 2>&1)" || run_status=$?
  echo "status $run_status; calls: $(paste -sd ';' "$state/calls"); output: ${run_output//$'\n'/ | }"
  [ -z "$(grep -vxF github "$state/plan.argv" || true)" ] || fail "a plan got other arguments than 'github': $(<"$state/plan.argv")"
}
expect_exit() { [ "$run_status" = "$1" ] || fail "$case_name: the exit is $run_status, not $1: $run_output"; }
# expect_calls <call>...: the children the run started, in order, each sleep without its seconds.
expect_calls() {
  local expected actual
  expected="$([ "$#" -eq 0 ] || printf '%s\n' "$@")"
  actual="$(sed 's/^sleep .*/sleep/' "$state/calls")"
  [ "$actual" = "$expected" ] || fail "$case_name: the calls were '${actual//$'\n'/ | }', not '${expected//$'\n'/ | }'"
}
expect_output_with() { grep -qF -- "$1" <<<"$run_output" || fail "$case_name: the output lacks '$1': $run_output"; }
items() { "$real_yq" -p json -oy 'length' "$state/open_items.json"; }

case_name="no difference"
fresh_world 0
run_check
expect_exit 0
expect_calls plan

for plan_status in 2 1; do
  case_name="a plan that ends $plan_status twice"
  fresh_world "$plan_status" "$plan_status"
  run_check
  expect_exit 0
  expect_calls plan sleep plan "gh issue list" "gh issue create"
  [ "$(items)" = 1 ] || fail "$case_name: $(items) items are open"
  for part in "Exit code: $plan_status" "scripts/apply_opentofu.sh github" docs/runbooks/apply-github-settings.md; do
    grep -qF -- "$part" "$state/item.body" || fail "$case_name: the item lacks '$part': $(<"$state/item.body")"
  done
  for planted in "$planted_repository" "$planted_setting"; do
    ! grep -qF -- "$planted" "$state/item.body" "$state/gh.argv" || fail "$case_name: what gh got holds the plan's '$planted'"
  done
  [ "$(grep -c -- '--repo overnightworks/platform ' "$state/gh.argv")" = 2 ] || fail "$case_name: gh asked another board: $(<"$state/gh.argv")"
done
[ -f "$repository_root/docs/runbooks/apply-github-settings.md" ] || fail "the runbook the item names does not exist"

# The pause outlasts what an apply under way can hold this run up for, which is at least its wait for the lock.
lock_wait_seconds="$(sed -n 's/^LOCK_WAIT_SECONDS=//p' "$repository_root/scripts/apply_opentofu.sh")"
pause_seconds="$(sed -n 's/^sleep //p' "$state/calls")"
[ "$pause_seconds" -gt "${lock_wait_seconds:?apply_opentofu.sh names no lock wait}" ] ||
  fail "the pause of $pause_seconds seconds does not outlast the lock wait of $lock_wait_seconds"

case_name="the next run while the item is open"
plans_end 2 2
: >"$state/calls"
run_check
expect_exit 0
expect_calls plan sleep plan "gh issue list"
[ "$(items)" = 1 ] || fail "$case_name: $(items) items are open"

case_name="a difference only in the first plan"
fresh_world 2 0
run_check
expect_exit 0
expect_calls plan sleep plan

case_name="a checkout behind origin/main"
fresh_world 0
commit_all landed
git -C "$checkout" reset --quiet --hard HEAD~1
run_check
expect_exit 0
expect_calls plan

# refused <case> <command>...: the change to the checkout is refused before any plan, and nothing is asked of GitHub.
refused() {
  case_name="$1"
  shift
  fresh_world
  "$@"
  run_check
  expect_exit 1
  expect_calls
  expect_output_with "nothing was planned"
}
commit_beside_main() {
  git -C "$checkout" -c core.hooksPath=/dev/null -c user.name=test -c user.email=test@example.invalid commit --quiet --allow-empty --message beside
}
change_a_declaration() { echo changed >>"$checkout/src/opentofu/github/main.tf"; }
add_an_untracked_file() { echo added >"$checkout/src/opentofu/github/untracked.tf"; }
add_an_ignored_file() { echo added >"$checkout/src/opentofu/github/ignored.auto.tfvars"; }
forget_origin_main() { git -C "$checkout" update-ref -d refs/remotes/origin/main; }
refused "a HEAD that is no commit of origin/main" commit_beside_main
refused "a checkout without origin/main" forget_origin_main
refused "a changed declaration" change_a_declaration
refused "an untracked file in src/opentofu" add_an_untracked_file
refused "an ignored file in src/opentofu" add_an_ignored_file

case_name="a declaration changed during the pause"
fresh_world 2
echo "echo changed >>'$checkout/src/opentofu/github/main.tf'" >"$state/during_the_pause"
run_check
expect_exit 1
expect_calls plan sleep
expect_output_with "nothing was planned"

# unreported <case> <gh failure marker> <call>...: two plans that end 1 and a board that does not take the item end the run
# with 1, and no item is open.
unreported() {
  case_name="$1"
  fresh_world 1 1
  : >"$state/$2"
  shift 2
  run_check
  expect_exit 1
  expect_calls plan sleep plan "$@"
  [ "$(items)" = 0 ] || fail "$case_name: $(items) items are open"
}
unreported "GitHub or the login out of reach" gh.fails "gh issue list"
unreported "an item gh refuses" gh.create.fails "gh issue list" "gh issue create"

case_name="a listing that is no JSON"
fresh_world 2 2
echo 'not JSON: [' >"$state/open_items.json"
run_check
expect_exit 1
expect_calls plan sleep plan "gh issue list"
