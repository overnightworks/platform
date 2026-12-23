#!/usr/bin/env bash
# The command behind `mise run keys:check`: checks every key of scripts/keys_check.yaml at its issuer or through its
# consumer, prints each key's name and outcome, and opens one step item on platform's board for each red key through aco's
# `step` tool. A value sent to its issuer is held in a file or in the cluster's copy of a registry Secret; a provider key
# that LiteLLM holds is asked for through LiteLLM with its master key and is never read; a password is only looked for in
# its Secret; a key judged through its consumer is never read, only the Ready condition of Flux's GitRepository that uses
# it. kubectl reads the cluster through the kubeconfig of the environment.
#   ok           the issuer accepts the key, asked directly or through its consumer, and it is not within 30 days of the
#                end date the issuer names, or the consumer is Ready.
#   red          the issuer refuses the key or says it is not active, the end date it names is within 30 days, the file
#                holding the key is missing, empty or unreadable, the value read from the file or Secret is empty or
#                holds a character outside a token's, the password is empty or missing from its Secret, or the consumer
#                says the issuer refused the key or its Secret is missing or unusable. The step item is opened unless an
#                item of its title is open, with or without its step; then nothing is written.
#   not checked  the issuer did not answer or answered nothing the check can judge, the consumer is not Ready for another
#                reason or says nothing, LiteLLM cannot be forwarded to or its master key is not usable, the task that
#                names the key's file failed, or kubectl could not read the Secret or GitRepository; no step, and the run
#                exits 1.
#   not proven   the password is in its Secret, and nothing is sent that could show the issuer accepts it.
# Exit 0 when every key is ok, not proven or red with its item open; 1 when a key is not checked or an item could not be
# written.
# Every run then writes the operator's key page, 0600, at the path the task keys:page-file prints, and prints its file link: per
# key what it is for, where it is held, its issuer and its renewal paste, then the master keys read from the one plaintext
# file of the platform-secrets checkout (named on the page when it is missing, never a failure), then the day and the
# outcome of the run. The same table, master-key file, outcomes and day give the same bytes. A page that cannot be written
# ends the run with 1.
# Output is names and outcomes, never a value. A value travels from its file or from kubectl's output through pipes and a
# shell variable to curl's standard input only, so no argument, environment variable, file, step or trace holds it:
# tracing and allexport, which an environment may switch on, end before it is read, and every name the script keeps a key
# or an answer in is dropped from the environment, since bash keeps the export mark of an inherited name.
{ set +xa; } 2>/dev/null
set -euo pipefail
unset key_value decoded encoded_key encoded_config answer body
export LC_ALL=C

script_directory="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=board_item.sh
source "$script_directory/board_item.sh"
# shellcheck source=clean_up.sh
source "$script_directory/clean_up.sh"
# shellcheck source=loopback_forward.sh
source "$script_directory/loopback_forward.sh"
# shellcheck source=litellm_provider_key.sh
source "$script_directory/litellm_provider_key.sh"

table="$script_directory/keys_check.yaml"
board_repository=overnightworks/platform
read_timeout_seconds="${KEYS_CHECK_READ_TIMEOUT_SECONDS:-20}"
warning_days=30
# LiteLLM's Service, which sits in the namespace of its name; its port is forwarded to this machine's loopback.
litellm_service=litellm
# The issuers' hosts: a row picks a verify kind and never a host, so no row sends a value anywhere else.
cloudflare_verify_url=https://api.cloudflare.com/client/v4/user/tokens/verify
github_verify_url=https://api.github.com/user
# The auths entry of the registry Secret that holds the GitHub token.
github_registry=ghcr.io
# The operator's master keys, written by him as plain text that names accounts and never a value, in the checkout of
# platform-secrets that the renewal pastes use.
master_keys_file="$HOME/git/platform-secrets/docs/master-keys.md"

# row_optional_field <name> <field>: the field of the table's row of that name, empty when the row holds none.
row_optional_field() {
  ROW_NAME="$1" yq -r ".keys[] | select(.name == strenv(ROW_NAME)) | .$2 // \"\"" "$table"
}

# row_field <name> <field>: the field of the table's row of that name, which must hold a value.
row_field() {
  local value
  value="$(row_optional_field "$1" "$2")"
  [ -n "$value" ] || {
    echo "keys:check: the row $1 of $table holds no $2" >&2
    exit 1
  }
  echo "$value"
}

# Where the key being checked is held, for the page: the file once its task has named it, else the task or the Secret; for
# a key judged through its consumer, the Secret the GitRepository names.
held_at=

# accept_value <where>: judges key_value, trimmed of surrounding blanks, which was read from <where>: a verdict of red, and
# a failure, when it is empty or holds a character outside a token's.
accept_value() {
  key_value="${key_value#"${key_value%%[![:space:]]*}"}"
  key_value="${key_value%"${key_value##*[![:space:]]}"}"
  if [ -z "$key_value" ]; then
    verdict red "$1 holds no token"
  elif [[ ! $key_value =~ ^[A-Za-z0-9._~+/=-]+$ ]]; then
    key_value=
    verdict red "$1 holds a character outside a token's"
  else
    return 0
  fi
  return 1
}

# read_value_from_file <name>: sets key_value to the first line of the file the row's path task prints; a verdict of
# unchecked, and a failure, when the task that names the file fails.
read_value_from_file() {
  local task path
  task="$(row_field "$1" path_task)"
  held_at="the file that the task $task prints"
  path="$(mise run "$task")" || {
    verdict unchecked "the task that names its file failed"
    return 1
  }
  held_at="the file $path"
  key_value=
  { IFS= read -r key_value <"$path"; } 2>/dev/null || true
  accept_value "the file $path"
}

# read_value_from_secret <name>: sets key_value to the password of the registry entry in the cluster's copy of the row's
# Secret; a verdict of unchecked, and a failure, when kubectl cannot read the Secret. The Secret's data is base64 text
# that holds the value, so it passes only through pipes and variables, never an argument or a file.
read_value_from_secret() {
  local namespace secret encoded_config
  namespace="$(row_field "$1" secret_namespace)"
  secret="$(row_field "$1" secret_name)"
  held_at="the cluster's Secret $namespace/$secret"
  encoded_config="$(timeout --foreground "$read_timeout_seconds" kubectl --namespace "$namespace" get secret "$secret" \
    --output 'jsonpath={.data.\.dockerconfigjson}' 2>/dev/null)" || {
    encoded_config=
    verdict unchecked "kubectl could not read the Secret $namespace/$secret"
    return 1
  }
  key_value="$(printf '%s' "$encoded_config" | base64 --decode 2>/dev/null |
    REGISTRY="$github_registry" yq -p json -r '.auths[strenv(REGISTRY)].password // ""' 2>/dev/null)" || key_value=
  encoded_config=
  accept_value "the Secret $namespace/$secret"
}

# read_value <name>: sets key_value from the row's file or Secret, as the row names one; a verdict and a failure unless
# the value is a token's.
read_value() {
  if [ -n "$(row_optional_field "$1" path_task)" ]; then read_value_from_file "$1"; else read_value_from_secret "$1"; fi
}

# judge_end_date <issuer> <date text>: ok unless the end date the issuer names is within the warning days; unchecked when
# the text is no date.
judge_end_date() {
  local end_epoch
  if ! end_epoch="$(date -u -d "$2" +%s 2>/dev/null)"; then
    verdict unchecked "$1's end date is no date"
  elif [ $((end_epoch - $(date -u +%s))) -lt $((warning_days * 86400)) ]; then
    verdict red "the token ends on $(date -u -d "@$end_epoch" +%F)"
  else
    verdict ok
  fi
}

# ask_issuer <url> [curl option...]: the request to an issuer's host, TLS only.
ask_issuer() {
  local url="$1"
  shift
  ask_with_bearer "$url" --proto '=https' --tlsv1.2 "$@"
}

# verify_cloudflare_token: asks Cloudflare's token verify with key_value and judges the answer.
verify_cloudflare_token() {
  local answer http_code body judgement success status expires_on
  answer="$(ask_issuer "$cloudflare_verify_url")" || {
    verdict unchecked "Cloudflare did not answer"
    return
  }
  http_code="${answer##*$'\n'}"
  body="${answer%$'\n'*}"
  case "$http_code" in
    200) ;;
    401 | 403)
      verdict red "Cloudflare refuses the token"
      return ;;
    *)
      verdict unchecked "Cloudflare answered HTTP $http_code"
      return ;;
  esac
  judgement="$(yq -p json -oy '.success, (.result.status // ""), (.result.expires_on // "none")' <<<"$body" 2>/dev/null)" || judgement=
  { read -r success && read -r status && read -r expires_on; } <<<"$judgement" || success=
  if [ "$success" != true ]; then
    verdict unchecked "Cloudflare's answer holds no verdict"
  elif [ -z "$status" ]; then
    verdict unchecked "Cloudflare's answer holds no token status"
  elif [ "$status" != active ]; then
    verdict red "Cloudflare reports the token as $status"
  elif [ "$expires_on" = none ]; then
    verdict ok
  else
    judge_end_date Cloudflare "$expires_on"
  fi
}

# verify_github_registry_token: asks GitHub's API with key_value and judges the status and the header
# GitHub-Authentication-Token-Expiration, which a token with an end date carries.
verify_github_registry_token() {
  local answer http_code expires_on
  answer="$(ask_issuer "$github_verify_url" --output /dev/null --dump-header -)" || {
    verdict unchecked "GitHub did not answer"
    return
  }
  http_code="${answer##*$'\n'}"
  case "$http_code" in
    200) ;;
    401)
      verdict red "GitHub refuses the token"
      return ;;
    *)
      verdict unchecked "GitHub answered HTTP $http_code"
      return ;;
  esac
  expires_on="$(grep -i '^github-authentication-token-expiration:' <<<"$answer" | head -n 1)" || expires_on=
  expires_on="$(tr -d '\r' <<<"${expires_on#*:}")"
  if [ -z "${expires_on//[[:space:]]/}" ]; then
    verdict ok
  else
    judge_end_date GitHub "$expires_on"
  fi
}

# verify_flux_git_source <name>: judges the deploy key by the Ready condition of the row's GitRepository, never by its
# Secret. Flux gives a refused key and an unreachable host the one reason GitOperationFailed, so the message tells the
# refusal of Go's SSH client apart; only the reason's code is ever printed.
verify_flux_git_source() {
  local namespace source_name repository condition status reason_code refused
  namespace="$(row_field "$1" source_namespace)"
  source_name="$(row_field "$1" source_name)"
  held_at="the deploy-key Secret of the cluster's GitRepository $namespace/$source_name"
  repository="$(timeout --foreground "$read_timeout_seconds" kubectl --namespace "$namespace" get gitrepository "$source_name" \
    --output json 2>/dev/null)" || {
    verdict unchecked "kubectl could not read the GitRepository $namespace/$source_name"
    return
  }
  condition="$(yq -p json -oy '(.status.conditions // [])[] | select(.type == "Ready") |
    (.status, .reason, ((.message // "") | contains("unable to authenticate")))' <<<"$repository" 2>/dev/null)" || condition=
  { read -r status && read -r reason_code && read -r refused; } <<<"$condition" || status=
  case "$status" in
    True)
      verdict ok ;;
    False)
      if [ "$reason_code" = AuthenticationFailed ]; then
        verdict red "Flux reports $reason_code for the deploy key's Secret"
      elif [ "$refused" = true ]; then
        verdict red "GitHub refuses the deploy key"
      else
        verdict unchecked "Flux reports $reason_code"
      fi ;;
    *)
      verdict unchecked "the GitRepository $namespace/$source_name holds no Ready verdict" ;;
  esac
}

# verify_litellm_provider_key <name> <anthropic|openai>: judges the provider key LiteLLM holds by asking LiteLLM, over one
# port-forward per run, for the provider's model list with LiteLLM's master key, the value of key master_key in the row's
# Secret; a verdict of unchecked when there is no forward, no usable master key or no answer.
verify_litellm_provider_key() {
  local name="$1" namespace secret port encoded_key answer
  namespace="$(row_field "$name" secret_namespace)"
  secret="$(row_field "$name" secret_name)"
  held_at="the cluster's Secret $namespace/$secret"
  if [ -z "$forward_port" ]; then
    port="$(service_port "$litellm_service" 2>/dev/null)" &&
      start_forward "$litellm_service" "$litellm_service" "$port" "$scratch/forward.log" || {
      verdict unchecked "no port-forward to LiteLLM's Service"
      return
    }
  fi
  encoded_key="$(timeout --foreground "$read_timeout_seconds" kubectl --namespace "$namespace" get secret "$secret" \
    --output 'jsonpath={.data.master_key}' 2>/dev/null)" || {
    verdict unchecked "kubectl could not read the Secret $namespace/$secret"
    return
  }
  decode "$encoded_key" 2>/dev/null || decoded=
  encoded_key=
  key_value="$decoded"
  decoded=
  [[ $key_value =~ ^[!-~]+$ ]] || {
    verdict unchecked "the Secret $namespace/$secret holds no usable master key"
    return
  }
  answer="$(ask_litellm_for_models "$2" "$forward_port")" || {
    verdict unchecked "LiteLLM did not answer"
    return
  }
  judge_litellm_answer "$2" "$answer"
}

# verify_secret_present <name>: whether the row's Secret holds the key secret_key, which kubectl's template says without
# printing it; a password that is there is not proven, since nothing is sent.
verify_secret_present() {
  local namespace secret key presence
  namespace="$(row_field "$1" secret_namespace)"
  secret="$(row_field "$1" secret_name)"
  key="$(row_field "$1" secret_key)"
  held_at="the cluster's Secret $namespace/$secret"
  presence="$(timeout --foreground "$read_timeout_seconds" kubectl --namespace "$namespace" get secret "$secret" \
    --output "go-template={{with .data}}{{if index . \"$key\"}}present{{end}}{{end}}" 2>/dev/null)" || {
    verdict unchecked "kubectl could not read the Secret $namespace/$secret"
    return
  }
  if [ "$presence" = present ]; then
    verdict unproven "present only"
  else
    verdict red "the Secret $namespace/$secret holds no $key"
  fi
}

# step_request <name> <reason>: the one JSON-RPC line that makes aco's `step` tool open the key's item. The row fixes
# every field but the purpose, which carries the day's reason.
step_request() {
  ROW_NAME="$1" ROW_PURPOSE="${2^}." BOARD_REPOSITORY="$board_repository" yq -o json -I0 '.keys[] | select(.name == strenv(ROW_NAME)) |
    {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "step", "arguments": {
      "repository": strenv(BOARD_REPOSITORY), "title": .step_title, "step": .step, "purpose": strenv(ROW_PURPOSE),
      "paste": .paste, "expected": .expected}}}' "$table"
}

# open_step <name> <reason>: opens the key's item unless one of its title is open; returns 1 when the board cannot be read
# or aco refuses, naming the step.
open_step() {
  local name="$1" title lookup_status=0 state response error
  title="$(row_field "$name" step_title)"
  state="$(board_item_state "$board_repository" "$title" "$read_timeout_seconds")" || lookup_status=$?
  if [ "$lookup_status" != 0 ]; then
    echo "keys:check: $name step failed: the lookup of its item at $board_repository failed (gh exit $lookup_status)" >&2
    return 1
  fi
  if [ "$state" = unreadable ]; then
    echo "keys:check: $name step failed: gh's listing of $board_repository is no JSON" >&2
    return 1
  fi
  if [ "$state" = open ]; then
    echo "keys:check: $name item exists"
    return 0
  fi
  response="$(step_request "$name" "$2" | timeout --foreground "$read_timeout_seconds" aco mcp)" || {
    echo "keys:check: $name step failed: aco mcp ended with exit $?" >&2
    return 1
  }
  if [ "$(yq -p json -oy '.result.isError' <<<"$response" 2>/dev/null)" != false ]; then
    error="$(yq -p json -oy '.result.content[0].text // .error.message // "no answer"' <<<"$response" 2>/dev/null | head -n 1)" || error="no answer"
    echo "keys:check: $name step failed: aco's step tool answered: $error" >&2
    return 1
  fi
  echo "keys:check: $name item opened"
}

# check_key <name>: one key's verdict, printed, and the step for a red one; returns 1 when the key is not checked or its
# step could not be written.
check_key() {
  local name="$1" kind
  kind="$(row_field "$name" verify)"
  outcome=
  reason=
  # Only a kind that sends the value to its issuer reads it.
  case "$kind" in
    cloudflare-token) if read_value "$name"; then verify_cloudflare_token; fi ;;
    github-registry-token) if read_value "$name"; then verify_github_registry_token; fi ;;
    flux-git-source) verify_flux_git_source "$name" ;;
    litellm-anthropic) verify_litellm_provider_key "$name" anthropic ;;
    litellm-openai) verify_litellm_provider_key "$name" openai ;;
    secret-present) verify_secret_present "$name" ;;
    *)
      echo "keys:check: $name names the verify kind $kind, which the script lacks" >&2
      return 1 ;;
  esac
  key_value=
  case "$outcome" in
    ok)
      echo "keys:check: $name ok" ;;
    unproven)
      echo "keys:check: $name not proven: $reason" ;;
    red)
      echo "keys:check: $name red: $reason"
      open_step "$name" "$reason" ;;
    *)
      echo "keys:check: $name not checked: $reason"
      return 1 ;;
  esac
}

# html_escape: standard input with the characters that HTML reads as markup replaced.
html_escape() {
  sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'
}

# escaped <text>: the text as HTML.
escaped() {
  printf '%s' "$1" | html_escape
}

# render_key_section <name>: the page's block for one key: what it is for, where it is held, its issuer and its paste.
# The page is rendered where errexit is off, so a row without a field returns 1 and the page is never moved into place.
render_key_section() {
  local name="$1" used_for issuer paste
  used_for="$(row_field "$name" used_for)" && issuer="$(row_field "$name" issuer)" && paste="$(row_field "$name" paste)" || return 1
  printf '<section>\n<h3>%s</h3>\n<dl>\n' "$(escaped "$name")"
  printf '<dt>What it is for</dt><dd>%s</dd>\n' "$(escaped "$used_for")"
  printf '<dt>Where it is held</dt><dd>%s</dd>\n' "$(escaped "${held_at_of[$name]}")"
  printf '<dt>Issuer</dt><dd>%s</dd>\n' "$(escaped "$issuer")"
  printf '<dt>Renew it with</dt><dd><pre>%s</pre></dd>\n</dl>\n</section>\n' "$(escaped "$paste")"
}

# render_master_keys: the page's master-key section: the operator's plaintext file, or the reason it cannot be read.
render_master_keys() {
  if [ -f "$master_keys_file" ] && [ -s "$master_keys_file" ] && [ -r "$master_keys_file" ]; then
    printf '<pre>'
    html_escape <"$master_keys_file" || return 1
    printf '</pre>\n'
  else
    printf '<p>The file %s is missing, empty or unreadable, so no master key is listed here.</p>\n' "$(escaped "$master_keys_file")"
  fi
}

# render_run: the page's last section: the day and the outcome of this run, and each key's outcome.
render_run() {
  local name
  printf '<p>Day: %s. Outcome: %s.</p>\n<ul>\n' "$(date -u +%F)" "$(escaped "$run_outcome")"
  for name in "${key_names[@]}"; do
    printf '<li>%s: %s</li>\n' "$(escaped "$name")" "$(escaped "${result_of[$name]}")"
  done
  printf '</ul>\n'
}

# render_page: the whole page, which holds the table's facts, the master-key file and the run's outcomes, never a value.
render_page() {
  local name
  cat <<'HEAD'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>The platform's keys</title>
<style>
body { font-family: sans-serif; max-width: 52rem; margin: 2rem auto; padding: 0 1rem; line-height: 1.5; }
section { border-top: 1px solid #bbb; padding-top: 0.5rem; }
dt { font-weight: bold; }
dd { margin: 0 0 0.5rem 0; }
pre { background: #eee; padding: 0.5rem; white-space: pre-wrap; }
</style>
</head>
<body>
<h1>The platform's keys</h1>
<h2>Keys the platform checks</h2>
HEAD
  for name in "${key_names[@]}"; do render_key_section "$name" || return 1; done
  printf '<h2>Your master keys</h2>\n'
  render_master_keys || return 1
  printf '<h2>The last check</h2>\n'
  render_run
  printf '</body>\n</html>\n'
}

# file_link <path>: the path as a file URL.
file_link() {
  printf 'file://%s' "$(printf '%s' "$1" | sed -e 's/%/%25/g' -e 's/ /%20/g' -e 's/#/%23/g' -e 's/?/%3F/g')"
}

# The page's temporary file while it is written, which the clean-up removes when the run ends or is stopped before the
# page replaces the earlier one. mktemp's name goes straight into it, as a signal's trap runs right after that assignment.
page_temporary=

# write_page: writes the page to the path of keys:page-file, 0600 since mktemp makes its file so, replacing the earlier
# page whole, and prints its file link; returns 1, naming what failed, when it cannot, a directory at the path included.
write_page() {
  local page_file
  page_file="$(mise run keys:page-file)" || {
    echo "keys:check: the page was not written: the task that names it failed" >&2
    return 1
  }
  page_temporary="$(mkdir -p "$(dirname "$page_file")" && mktemp "$page_file.XXXXXX")" || {
    echo "keys:check: the page was not written: $page_file cannot be created" >&2
    return 1
  }
  render_page >"$page_temporary" && mv -fT "$page_temporary" "$page_file" || {
    rm -f "$page_temporary"
    echo "keys:check: the page was not written: $page_file cannot be rendered or replaced" >&2
    return 1
  }
  echo "keys:check: page $(file_link "$page_file")"
}

# clean_up: ends the port-forward and removes the temporary files, on every exit but SIGKILL.
clean_up() {
  stop_forward
  rm -rf "$scratch"
  [ -z "$page_temporary" ] || rm -f "$page_temporary"
}
scratch=
clean_up_at_end clean_up
scratch="$(mktemp -d)"

mapfile -t key_names < <(yq -r '.keys[].name' "$table")
declare -A held_at_of result_of
failed=false
ok_count=0
red_count=0
unchecked_count=0
unproven_count=0
for key_name in "${key_names[@]}"; do
  step_status=0
  check_key "$key_name" || step_status=$?
  held_at_of[$key_name]="$held_at"
  case "$outcome" in
    ok)
      ok_count=$((ok_count + 1))
      result_of[$key_name]=ok ;;
    unproven)
      unproven_count=$((unproven_count + 1))
      result_of[$key_name]="not proven: $reason" ;;
    red)
      red_count=$((red_count + 1))
      result_of[$key_name]="red: $reason"
      [ "$step_status" = 0 ] || result_of[$key_name]+="; its step could not be written" ;;
    *)
      unchecked_count=$((unchecked_count + 1))
      result_of[$key_name]="not checked: ${reason:-no verdict}" ;;
  esac
  [ "$step_status" = 0 ] || failed=true
done
run_outcome="$ok_count ok, $red_count red, $unchecked_count not checked, $unproven_count not proven"
write_page || failed=true
[ "$failed" = false ]
