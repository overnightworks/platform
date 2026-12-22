# shellcheck shell=bash
# Sourced by the cells under tests/keys/. It builds the world scripts/keys_check.sh runs in: fakes of mise (which prints
# the token file's and the page's path), kubectl (which prints the registry Secret's data and Flux's
# GitRepository), curl (which keeps what it
# reads on stdin and answers as Cloudflare or GitHub would by the host it is asked), gh (which lists the open items of the
# board), aco (whose `mcp` judges the step as aco's rules do and then opens its item on the board) and date (which names a
# fixed day), with a planted value in the token file and in the Secret. After every run it proves that the value is in no
# output, no trace, no argument or environment of a child, no field of the step and not on the page, whatever the
# scenario.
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
fake_day=2026-12-08
planted_value="planted-token-$$-${RANDOM}${RANDOM}"

# Each fake keeps its argv and its own environment under $state/records and appends its name to $state/calls; what curl
# reads on stdin goes to $state/received, which holds the value on purpose and is not scanned.
cat >"$fake_bin/mise" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STATE/records/mise.argv"
env >>"$STATE/records/mise.environment"
echo "mise $*" >>"$STATE/calls"
case "$*" in
  "run cloudflare:token-file")
    [ ! -e "$STATE/mise.fails" ] || { echo "fake mise: the task failed" >&2; exit 1; }
    echo "$TOKEN_FILE" ;;
  "run keys:page-file") echo "$PAGE_FILE" ;;
  *) echo "fake mise: unexpected $*" >&2; exit 2 ;;
esac
FAKE
cat >"$fake_bin/date" <<'FAKE'
#!/usr/bin/env bash
if [ "$*" = "-u +%F" ]; then echo "$FAKE_DAY"; else exec /usr/bin/date "$@"; fi
FAKE
cat >"$fake_bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STATE/records/kubectl.argv"
env >>"$STATE/records/kubectl.environment"
echo kubectl >>"$STATE/calls"
case "$*" in
  "--namespace $SECRET_NAMESPACE get secret $SECRET_NAME --output jsonpath={.data.\\.dockerconfigjson}")
    [ ! -e "$STATE/kubectl.fails" ] || { echo "fake kubectl: the API server is unreachable" >&2; exit 1; }
    cat "$STATE/secret.data" ;;
  "--namespace $SOURCE_NAMESPACE get gitrepository $SOURCE_NAME --output json")
    case "$(<"$STATE/gitrepository.mode")" in
      fail) echo "fake kubectl: the API server is unreachable" >&2; exit 1 ;;
      hang) exec sleep 600 ;;
    esac
    cat "$STATE/gitrepository.json" ;;
  *) echo "fake kubectl: unexpected $*" >&2; exit 2 ;;
esac
FAKE
cat >"$fake_bin/curl" <<'FAKE'
#!/usr/bin/env bash
arguments="$*"
printf '%s\n' "${arguments//$'\n'/ }" >>"$STATE/records/curl.argv"
env >>"$STATE/records/curl.environment"
echo curl >>"$STATE/calls"
case "${*: -1}" in
  https://api.cloudflare.com/*) issuer=cloudflare ;;
  https://api.github.com/*) issuer=github ;;
  *) echo "fake curl: unexpected $*" >&2; exit 2 ;;
esac
cat >"$STATE/received/$issuer.stdin"
case "$(<"$STATE/$issuer.mode")" in
  fail) exit 28 ;;
  hang) exec sleep 600 ;;
esac
if [ "$issuer" = github ]; then
  # --dump-header - then --write-out: the status line and headers, a blank line, then the code on its own line.
  printf 'HTTP/2 %s\r\n%s\r\n\r\n\n%s\n' "$(<"$STATE/github.code")" "$(<"$STATE/github.headers")" "$(<"$STATE/github.code")"
else
  printf '%s\n%s\n' "$(<"$STATE/cloudflare.body")" "$(<"$STATE/cloudflare.code")"
fi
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

# fresh_world: the defaults of every scenario: a token file and a registry Secret holding the planted value, no open item,
# a Cloudflare and a GitHub that answer an active token without an end date, a GitRepository that is Ready, a kubectl, a gh
# and an aco that work.
fresh_world() {
  rm -rf "$state"
  mkdir -p "$state/records" "$state/received"
  : >"$state/calls"
  echo '[]' >"$state/open_items.json"
  echo ok >"$state/aco.mode"
  token_file="$world/token"
  page_file="$world/data/platform/keys.html"
  rm -rf "$world/data" "$world/home/git"
  master_keys_path="$world/home/git/platform-secrets/docs/master-keys.md"
  printf '%s\n' "$planted_value" >"$token_file"
  cloudflare_says 200 true active ""
  secret_holds "$planted_value"
  github_says 200 ""
  source_is True Succeeded "stored artifact for revision 'main@sha1:0123456789'"
}

# source_is <status> <reason> <message>: the Ready condition of the GitRepository Flux reads, beside another condition.
source_is() {
  echo answer >"$state/gitrepository.mode"
  STATUS="$1" REASON="$2" MESSAGE="$3" yq -n -o json '.status.conditions = [
    {"type": "ArtifactInStorage", "status": "True", "reason": "Succeeded", "message": "another condition"},
    {"type": "Ready", "status": strenv(STATUS), "reason": strenv(REASON), "message": strenv(MESSAGE)}]' >"$state/gitrepository.json"
}
# source_says <json>: the GitRepository kubectl prints is the given text.
source_says() {
  echo answer >"$state/gitrepository.mode"
  printf '%s' "$1" >"$state/gitrepository.json"
}
# source_does_not_answer <fail|hang>: kubectl ends with an error on the GitRepository, or runs until a signal ends it.
source_does_not_answer() { echo "$1" >"$state/gitrepository.mode"; }

# secret_holds <token>: the registry Secret's .dockerconfigjson as kubectl prints it, a token for ghcr.io under auths.
secret_holds() {
  TOKEN="$1" yq -n -o json -I0 '.auths["ghcr.io"] = {"username": "a-login", "password": strenv(TOKEN), "auth": "not-the-value"}' | base64 --wrap=0 >"$state/secret.data"
}
# secret_holds_config <json>: a .dockerconfigjson that is the given text.
secret_holds_config() { printf '%s' "$1" | base64 --wrap=0 >"$state/secret.data"; }
kubectl_fails() { : >"$state/kubectl.fails"; }

# github_says <http code> <end date or empty>: GitHub's answer for the token, with the end date in the header
# GitHub-Authentication-Token-Expiration when there is one.
github_says() {
  echo answer >"$state/github.mode"
  echo "$1" >"$state/github.code"
  printf 'server: github.com%s' "${2:+$'\r\n'GitHub-Authentication-Token-Expiration: $2}" >"$state/github.headers"
}
# github_does_not_answer <fail|hang>: curl ends with an error, or runs until a signal ends it.
github_does_not_answer() { echo "$1" >"$state/github.mode"; }
# github_end_date_in <n>: the end date GitHub names for a token that ends n days from now, in its format.
github_end_date_in() { date -u -d "+$1 days" '+%Y-%m-%d %H:%M:%S UTC'; }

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
# master_keys_file_holds <text>: the operator's master-key file in the checkout of platform-secrets the script reads.
master_keys_file_holds() {
  mkdir -p "$(dirname "$master_keys_path")"
  printf '%s' "$1" >"$master_keys_path"
}
board_holds_item() { TITLE="$1" yq -i -p json -o json -I0 '. += [{"title": strenv(TITLE)}]' "$state/open_items.json"; }
mise_fails() { : >"$state/mise.fails"; }
forge_fails() { : >"$state/gh.fails"; }
aco_answers() { echo "$1" >"$state/aco.mode"; }
# row_value <field>: the field of the row of key_under_test, which the script reads from the same file.
row_value() { row_value_of "$key_under_test" "$1"; }
row_value_of() { KEY="$1" yq -r ".keys[] | select(.name == strenv(KEY)) | .$2 // \"\"" "$key_table"; }

# run_keys_check: runs the script, which checks every row of the table, in an environment of synthetic values only, apart
# from the fakes' state; sets run_status, run_output and run_errors, and proves the value stayed out. A cell asserts the row
# key_under_test; the other rows are ok in the world fresh_world makes.
run_keys_check() {
  run_status=0
  env -i "PATH=$fake_bin:/usr/bin:/bin" "HOME=$world/home" "STATE=$state" "TOKEN_FILE=$token_file" "PAGE_FILE=$page_file" "FAKE_DAY=$fake_day" \
    "SECRET_NAMESPACE=$(row_value_of ghcr-pull secret_namespace)" "SECRET_NAME=$(row_value_of ghcr-pull secret_name)" \
    "SOURCE_NAMESPACE=$(row_value_of platform-secrets-deploy-key source_namespace)" \
    "SOURCE_NAME=$(row_value_of platform-secrets-deploy-key source_name)" \
    "KEYS_CHECK_READ_TIMEOUT_SECONDS=${read_timeout_seconds:-10}" "${extra_environment[@]}" \
    bash "${bash_options[@]}" "$repository_root/scripts/keys_check.sh" >"$world/output" 2>"$world/errors" || run_status=$?
  run_output="$(<"$world/output")"
  run_errors="$(<"$world/errors")"
  echo "status $run_status; output: ${run_output//$'\n'/ | }; errors: ${run_errors//$'\n'/ | }"
  expect_value_stays_out
}
extra_environment=()
bash_options=()
key_under_test=cloudflare-zone-token

# expect_value_stays_out: neither the value nor the base64 text a Secret read prints holds in anything the run printed,
# logged or passed to a child.
expect_value_stays_out() {
  local scanned forbidden encoded_config
  encoded_config="$(<"$state/secret.data")"
  for scanned in "$world/output" "$world/errors" "$state/calls" "$state"/records/* "$page_file"; do
    for forbidden in "$planted_value" "$encoded_config"; do
      [ ! -f "$scanned" ] || [ -z "$forbidden" ] || ! grep -qF -- "$forbidden" "$scanned" || fail "the value is in ${scanned#"$world"/}"
    done
  done
}
expect_exit() { [ "$run_status" = "$1" ] || fail "the exit is $run_status, not $1: $run_output $run_errors"; }
# expect_row_output <outcome text>: the one line the run printed for key_under_test is "keys:check: <name> <text>", and
# no other line names the row.
expect_row_output() {
  local name lines
  name="$(row_value name)"
  lines="$(grep -F -- "keys:check: $name " <<<"$run_output" || true)"
  [ "$lines" = "keys:check: $name $1" ] || fail "the lines for $name are '${lines//$'\n'/ | }', not '$1': $run_output"
}
expect_line() { grep -qxF -- "$1" <<<"$run_output" || fail "the output has no line '$1': $run_output"; }
expect_error_line_with() { grep -qF -- "$1" <<<"$run_errors" || fail "the errors hold no '$1': $run_errors"; }
# ok_calls_of_row <name>: the children the run starts for a row that is ok in the world fresh_world makes.
ok_calls_of_row() {
  case "$1" in
    cloudflare-zone-token) printf '%s\n' "mise run cloudflare:token-file" curl ;;
    ghcr-pull) printf '%s\n' kubectl curl ;;
    platform-secrets-deploy-key) printf '%s\n' kubectl ;;
    *) fail "the world holds no fakes for the row $1" ;;
  esac
}
# expect_calls <call>...: the children the run started, in order, as the fakes logged them: the given ones are those of
# key_under_test, every other row of the table, in its order, is ok, and the page's path is asked last.
expect_calls() {
  local expected="" actual row
  while IFS= read -r row; do
    if [ "$row" = "$key_under_test" ]; then
      expected+="$(printf '%s\n' "$@")"$'\n'
    else
      expected+="$(ok_calls_of_row "$row")"$'\n'
    fi
  done < <(yq -r '.keys[].name' "$key_table")
  expected+="mise run keys:page-file"
  actual="$(<"$state/calls")"
  [ "$actual" = "$expected" ] || fail "the calls were '${actual//$'\n'/ | }', not '${expected//$'\n'/ | }'"
}
expect_no_aco_call() { ! grep -q '^aco ' "$state/calls" || fail "aco was called: $(<"$state/calls")"; }
# expect_value_reached <cloudflare|github>: curl read the value on its stdin when it asked that issuer.
expect_value_reached() {
  grep -qF -- "$planted_value" "$state/received/$1.stdin" || fail "curl did not read the value on its stdin for $1"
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
