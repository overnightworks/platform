# shellcheck shell=bash
# Sourced by the cells under tests/keys/. It builds the world scripts/keys_check.sh runs in: fakes of mise (which prints
# the token file's path), curl (which keeps what it reads on stdin and answers as Cloudflare would), gh (which lists the
# open items of the board) and aco (whose `mcp` judges the step as aco's rules do and then opens its item on the board),
# with a planted value in the token file. After every run it proves that the value is in no output, no trace, no argument
# or environment of a child and no field of the step, whatever the scenario.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
key_table="$repository_root/scripts/keys_check.yaml"
real_yq="$(command -v yq)"
world="$(mktemp -d)"
trap 'rm -rf "$world"' EXIT
state="$world/state"
fake_bin="$world/bin"
mkdir "$fake_bin" "$world/home"
ln -s "$real_yq" "$fake_bin/yq"
planted_value="planted-token-$$-${RANDOM}${RANDOM}"

# Each fake keeps its argv and its own environment under $state/records and appends its name to $state/calls; what curl
# reads on stdin goes to $state/received, which holds the value on purpose and is not scanned.
cat >"$fake_bin/mise" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STATE/records/mise.argv"
env >>"$STATE/records/mise.environment"
echo "mise $*" >>"$STATE/calls"
[ "$*" = "run cloudflare:token-file" ] || { echo "fake mise: unexpected $*" >&2; exit 2; }
[ ! -e "$STATE/mise.fails" ] || { echo "fake mise: the task failed" >&2; exit 1; }
echo "$TOKEN_FILE"
FAKE
cat >"$fake_bin/curl" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STATE/records/curl.argv"
env >>"$STATE/records/curl.environment"
echo curl >>"$STATE/calls"
cat >"$STATE/received/curl.stdin"
case "$(<"$STATE/cloudflare.mode")" in
  fail) exit 28 ;;
  hang) exec sleep 600 ;;
esac
printf '%s\n%s\n' "$(<"$STATE/cloudflare.body")" "$(<"$STATE/cloudflare.code")"
FAKE
cat >"$fake_bin/gh" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STATE/records/gh.argv"
env >>"$STATE/records/gh.environment"
echo "gh $1 $2" >>"$STATE/calls"
[ ! -e "$STATE/gh.fails" ] || { echo "fake gh: the forge is unreachable" >&2; exit 1; }
cat "$STATE/open_items.json"
FAKE
cat >"$fake_bin/aco" <<'FAKE'
#!/usr/bin/env bash
cat >"$STATE/records/aco.stdin"
printf '%s\n' "$*" >>"$STATE/records/aco.argv"
env >>"$STATE/records/aco.environment"
echo "aco $*" >>"$STATE/calls"
case "$(<"$STATE/aco.mode")" in
  exit) exit 3 ;;
  error) refusal="the board refuses the step" ;;
  *) refusal=
esac
request="$(<"$STATE/records/aco.stdin")"
field() { yq -p json -oy ".params.arguments.$1 // \"\"" <<<"$request"; }
# What aco's `step` refuses: an argument it does not know, a blank one, a line of more words than its rule gives, and a
# paste that is no one command.
if [ -z "$refusal" ]; then
  [ "$(yq -p json -oy '.params.name' <<<"$request")" = step ] || refusal="not the step tool"
  [ "$(yq -p json -oy '.params.arguments | keys | sort | join(" ")' <<<"$request")" = "expected paste purpose repository step title" ] || refusal="the arguments do not fit"
  for argument in step purpose expected paste title repository; do
    value="$(field "$argument")"
    [ -n "$value" ] && [ "$(wc -l <<<"$value")" = 1 ] || refusal="$argument must be one line and not blank"
  done
  [ "$(wc -w <<<"$(field step)")" -le 15 ] || refusal="step must be at most 15 words"
  [ "$(wc -w <<<"$(field purpose)")" -le 20 ] || refusal="purpose must be at most 20 words"
  [ "$(wc -w <<<"$(field expected)")" -le 20 ] || refusal="expected must be at most 20 words"
  # shellcheck disable=SC2016 # the pattern names the characters, not an expansion
  [[ "$(field paste)" =~ ^(cd\ [^\ ]+\ \&\&\ )?[^\&\|\;\`\$]+$ ]] || refusal="paste must be one command"
fi
if [ -n "$refusal" ]; then
  REFUSAL="$refusal" yq -n -o json -I0 '{"jsonrpc": "2.0", "id": 1, "result": {"content": [{"type": "text", "text": strenv(REFUSAL)}], "isError": true}}'
  exit 0
fi
TITLE="$(field title)" yq -i -p json -o json -I0 '. += [{"title": strenv(TITLE)}]' "$STATE/open_items.json"
echo '{"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":"{}"}],"isError":false}}'
FAKE
chmod +x "$fake_bin"/*

# fresh_world: the defaults of every scenario: a token file holding the planted value, no open item, a Cloudflare that
# answers an active token without an end date, a gh and an aco that work.
fresh_world() {
  rm -rf "$state"
  mkdir -p "$state/records" "$state/received"
  : >"$state/calls"
  echo '[]' >"$state/open_items.json"
  echo ok >"$state/aco.mode"
  token_file="$world/token"
  printf '%s\n' "$planted_value" >"$token_file"
  cloudflare_says 200 true active ""
}

# cloudflare_says <http code> <success> <status> <expires_on or empty>: Cloudflare's verify answer.
cloudflare_says() {
  echo answer >"$state/cloudflare.mode"
  echo "$1" >"$state/cloudflare.code"
  printf '{"success":%s,"errors":[],"result":{"id":"id-of-the-token","status":"%s"%s}}' "$2" "$3" "${4:+,\"expires_on\":\"$4\"}" >"$state/cloudflare.body"
}
# cloudflare_says_raw <http code> <body>: an answer that is no verdict.
cloudflare_says_raw() {
  echo answer >"$state/cloudflare.mode"
  echo "$1" >"$state/cloudflare.code"
  printf '%s' "$2" >"$state/cloudflare.body"
}
# cloudflare_does_not_answer <fail|hang>: curl ends with an error, or runs until a signal ends it.
cloudflare_does_not_answer() { echo "$1" >"$state/cloudflare.mode"; }
# days_from_now <n>: the timestamp Cloudflare names for a token that ends n days from now.
days_from_now() { date -u -d "+$1 days" +%Y-%m-%dT%H:%M:%SZ; }
board_holds_item() { TITLE="$1" yq -i -p json -o json -I0 '. += [{"title": strenv(TITLE)}]' "$state/open_items.json"; }
mise_fails() { : >"$state/mise.fails"; }
forge_fails() { : >"$state/gh.fails"; }
aco_answers() { echo "$1" >"$state/aco.mode"; }
# row_value <field>: the field of the table's first row, which the script reads from the same file.
row_value() { yq -r ".keys[0].$1" "$key_table"; }

# run_keys_check: runs the script in an environment of synthetic values only, apart from the fakes' state;
# sets run_status, run_output and run_errors, and proves the value stayed out.
run_keys_check() {
  run_status=0
  env -i "PATH=$fake_bin:/usr/bin:/bin" "HOME=$world/home" "STATE=$state" "TOKEN_FILE=$token_file" \
    "KEYS_CHECK_READ_TIMEOUT_SECONDS=${read_timeout_seconds:-10}" "${extra_environment[@]}" \
    bash "${bash_options[@]}" "$repository_root/scripts/keys_check.sh" >"$world/output" 2>"$world/errors" || run_status=$?
  run_output="$(<"$world/output")"
  run_errors="$(<"$world/errors")"
  echo "status $run_status; output: ${run_output//$'\n'/ | }; errors: ${run_errors//$'\n'/ | }"
  expect_value_stays_out
}
extra_environment=()
bash_options=()

expect_value_stays_out() {
  local scanned
  for scanned in "$world/output" "$world/errors" "$state/calls" "$state"/records/*; do
    [ ! -e "$scanned" ] || ! grep -qF -- "$planted_value" "$scanned" || fail "the value is in ${scanned#"$world"/}"
  done
}
expect_exit() { [ "$run_status" = "$1" ] || fail "the exit is $run_status, not $1: $run_output $run_errors"; }
expect_line() { grep -qxF -- "$1" <<<"$run_output" || fail "the output has no line '$1': $run_output"; }
expect_error_line_with() { grep -qF -- "$1" <<<"$run_errors" || fail "the errors hold no '$1': $run_errors"; }
# expect_calls <call>...: the children the run started, in order, as the fakes logged them.
expect_calls() {
  local expected actual
  expected="$(printf '%s\n' "$@")"
  actual="$(<"$state/calls")"
  [ "$actual" = "$expected" ] || fail "the calls were '${actual//$'\n'/ | }', not '${expected//$'\n'/ | }'"
}
expect_no_aco_call() { ! grep -q '^aco ' "$state/calls" || fail "aco was called: $(<"$state/calls")"; }
expect_value_reached_cloudflare() {
  grep -qF -- "$planted_value" "$state/received/curl.stdin" || fail "curl did not read the value on its stdin"
}
# expect_step_of_the_row <purpose text>: aco was called once with the table's fixed fields and a purpose that holds the text.
expect_step_of_the_row() {
  local request="$state/records/aco.stdin" field
  [ "$(grep -c '^aco ' "$state/calls")" = 1 ] || fail "aco was not called once: $(<"$state/calls")"
  for field in step_title:title step:step paste:paste expected:expected; do
    [ "$(yq -p json -oy ".params.arguments.${field#*:}" "$request")" = "$(row_value "${field%%:*}")" ] ||
      fail "the step's ${field#*:} is not the row's ${field%%:*}"
  done
  [[ "$(yq -p json -oy '.params.arguments.purpose' "$request")" == *"$1"* ]] || fail "the step's purpose lacks '$1': $(<"$request")"
  [ "$(yq -p json -oy '.params.arguments.repository' "$request")" = "$(sed -n 's/.*--repo \([^ ]*\).*/\1/p' "$state/records/gh.argv" | head -n 1)" ] ||
    fail "the step goes to another repository than the lookup read"
}
