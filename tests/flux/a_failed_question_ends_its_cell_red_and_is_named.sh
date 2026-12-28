#!/usr/bin/env bash
# A cell that asks its questions side by side (tests/client_pod.sh) ends red when one of them fails, names that one
# alone and prints what every question said in the order of the starts; with every question answered it goes on.
# Usage: mise exec -- tests/flux/a_failed_question_ends_its_cell_red_and_is_named.sh
set -euo pipefail

# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
helpers="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/client_pod.sh"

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
