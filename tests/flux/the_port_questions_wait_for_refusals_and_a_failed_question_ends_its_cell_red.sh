#!/usr/bin/env bash
# The port questions a probe Pod asks (tests/client_pod.sh) report a marked target open unless it closes and stays
# closed, and an allowed one open once it answers. A cell that asks its questions side by side ends red when one of them
# fails, names that one alone and prints what every question said in the order of the starts; with every question
# answered it goes on. A cell's exit trap that ends the questions still goes on to its deletions when one failed.
# Usage: mise exec -- tests/flux/the_port_questions_wait_for_refusals_and_a_failed_question_ends_its_cell_red.sh
set -euo pipefail

# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
helpers="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/client_pod.sh"
# shellcheck source=../client_pod.sh
source "$helpers"

# Stand-ins first on PATH: nc answers each question of a host with the next status of its plan, 0 open and 1 closed, the
# last one from then on; sleep only advances the clock that date reads, so no case waits.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
cat >"$work/bin/nc" <<'STAND_IN'
#!/bin/sh
plan="$STAND_IN/plan.$4"
read -r status rest <"$plan"
[ -z "$rest" ] || echo "$rest" >"$plan"
exit "$status"
STAND_IN
cat >"$work/bin/sleep" <<'STAND_IN'
#!/bin/sh
echo "$1" >>"$STAND_IN/clock"
STAND_IN
cat >"$work/bin/date" <<'STAND_IN'
#!/bin/sh
awk '{ seconds += $1 } END { print seconds + 0 }' "$STAND_IN/clock"
STAND_IN
chmod +x "$work"/bin/*

# expect_lines <what it shows> <lines> <[!]host:port=plan>...: the shell text a probe Pod runs, asked these targets,
# prints exactly the lines.
expect_lines() {
  local shows="$1" expected="$2" question target host targets=() output
  shift 2
  rm -f "$work"/plan.* "$work/clock"
  : >"$work/clock"
  for question; do
    target="${question%%=*}"
    host="${target#!}"
    echo "${question#*=}" >"$work/plan.${host%:*}"
    targets+=("$target")
  done
  output="$(STAND_IN="$work" PATH="$work/bin:$PATH" sh -c "$egress_questions" sh "${targets[@]}")"
  [ "$output" = "$expected" ] || fail "$shows: the questions printed '$output', not '$expected'"
  echo "$shows"
}
expect_lines "a marked target open at first that then closes is closed" "a:1 closed" '!a:1=0 0 1'
expect_lines "a marked target that stays open is open" "a:1 open" '!a:1=0'
expect_lines "a marked target that opens again on the third try after it closed is open" "a:1 open" '!a:1=1 1 1 0 1'
expect_lines "an allowed target refused at first that then answers is open" "a:1 open" 'a:1=1 1 0'
expect_lines "an allowed target that would answer only the thirteenth question is closed" "a:1 closed" \
  'a:1=1 1 1 1 1 1 1 1 1 1 1 1 0'
expect_lines "each target keeps its line in the order given, without the mark" \
  "a:1 open"$'\n'"b:2 closed"$'\n'"c:3 open" 'a:1=1 0' '!b:2=0 1' 'c:3=0'

# cell <status of the second question's first command>: a cell of three questions, run as a script of its own.
cell() {
  bash -c '
    set -euo pipefail
    source "$1"
    question() { echo "$1 asks"; return "$2"; }
    second_question() { question second "$1"; echo "second answered"; }
    start_question first question first 0
    start_question second second_question "$2"
    start_question third question third 0
    end_questions
    echo "the cell goes on"
  ' cell "$helpers" "$1"
}

status=0
output="$(cell 7 2>&1)" || status=$?
[ "$status" -ne 0 ] || fail "a cell with a failed question ended green: $output"
grep -qxF '::error::the questions that failed: second' <<<"$output" ||
  fail "the cell did not name the failed question alone: $output"
[[ $output == *"first asks"*"second asks"*"third asks"* ]] ||
  fail "the cell did not print what every question said in the order of the starts: $output"
[[ $output != *"second answered"* && $output != *"the cell goes on"* ]] ||
  fail "the failed question or its cell went on after the failure: $output"
echo "one failed question ends its cell red and is named"

output="$(cell 0 2>&1)" || fail "a cell with every question answered ended red: $output"
[[ $output == *"second answered"*"third asks"*"the cell goes on"* ]] ||
  fail "a cell with every question answered did not go on: $output"
echo "a cell with every question answered goes on"

# A cell that fails between its questions ends them in its exit trap, before it deletes what they ask from.
output="$(bash -c '
  set -euo pipefail
  source "$1"
  question() { sleep 1; echo "asked"; return 1; }
  delete_after_the_questions() {
    end_questions || echo "a question failed"
    echo "deletes"
  }
  trap delete_after_the_questions EXIT
  start_question only question
  fail "a check between the questions"
' cell "$helpers" 2>&1)" && fail "a cell that failed between its questions ended green: $output"
[[ $output == *"a check between the questions"*"asked"*"the questions that failed: only"*"a question failed"*"deletes"* ]] ||
  fail "the exit trap did not end the questions and go on to its deletions: $output"
echo "a cell's exit trap ends the questions before its deletions and goes on to them when one failed"
