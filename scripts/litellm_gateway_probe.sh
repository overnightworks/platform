#!/usr/bin/env bash
# The command behind `mise run litellm:gateway-probe`: asks the live gateway, on LiteLLM's chat route, the only route for a
# model call that litellm-front serves an app, what the apps rest on, each question on text/sonnet-medium and
# text/haiku-fast unless it names one. A question stays while its caller below does:
#   4, 5, 6, 8  deferred tools, references in a tool result and the cache around both: agents' gateway request sends
#               defer_loading and tool_reference parts, and personas loads tools that way over a prefix it keeps cached
#   7           a tool call and result the model never made, replayed: personas tells its skill reads and tool loads so
#   9           what a key promises on a call: the budget and parallel limit of infrastructure/litellm/keys.yaml, the
#               caching marks of its prompt_caching and the spend log row docs/operations.md reads per call
#   11          the window and prices of /model/info: agents' model prices, from which personas plans its summary
#   13          a summary call over earlier messages reads their cache: the summary personas plans
#   16          the write split by lifetime, streamed and not: agents reads the 1-hour part of each round's writes
#   18          a tool result that mixes text with a tool reference: agents answers a load with references alone, and a
#               bump shows whether that still has to be so
#   19          a history message the client marked for the cache beside the top-level automatic mark: agents' mark at
#               the end of a caller's cached prefix
#   scripts/litellm_gateway_probe.sh           makes a key of its own with the master key (every text name, a budget of
#                                              5 USD, prompt caching on, an alias new to the run), sends synthetic
#                                              requests under one test person, each prompt new to the run so that the first
#                                              request writes the cache, prints one line per question and model
#                                              (number and tags, where, the answer, the usage fields and statuses that show
#                                              it, never a reply body) and the run's cost from the spend log; exits 1 when the
#                                              key cannot be made, a plain request is refused or a key cannot be removed
#   scripts/litellm_gateway_probe.sh --question <number> [--model <name>]...
#                                              runs one question alone (the numbers of alone_questions) with only the setup it
#                                              needs: the key, the plain check, a calibration request per model
#                                              where its flow has one, its lines, then the cost; a question whose models come
#                                              from arguments (4) asks the --model names, each a text name /v1/models lists,
#                                              else the pair above; any other question ends 1 on --model
#   scripts/litellm_gateway_probe.sh --remove  deletes the test person's customer row and any probe key a killed run left
# Both probe keys are deleted on every exit, a failure included; only SIGKILL leaves one, which --remove clears. The second
# key has a budget of one millionth of a dollar and shows the budget. The run deletes the test person's row first, so the
# person's own budget never carries an earlier run's spend. It takes a few minutes and spends at most the main key's 5 USD.
# It writes the key rows until they are deleted, the test person's row and one spend log row per call. The run's cost is
# the sum of the successful spend log rows of both keys; it exits 1 when the log never holds as many as calls answered 200.
# Values travel as litellm_keys.sh says, from kubectl's stdout or a shell variable to curl's stdin, never into an argument,
# a URL or an output; a failure names the step and the HTTP status, never a body. A request body holds only synthetic
# text and goes through a file in the scratch directory.
{ set +x; } 2>/dev/null
set -euo pipefail
# shellcheck source=litellm_keys.sh
source "$(dirname "${BASH_SOURCE[0]}")/litellm_keys.sh"
command_name=gateway-probe
# The port-forward lives through the whole run, the removal of the keys at its end included.
forward_limit=30m

# The only person this command sends for; its customer row is what --remove deletes.
probe_person=fp-litellm-gateway-probe
key_alias_prefix=gateway-probe
sonnet_model=text/sonnet-medium
haiku_model=text/haiku-fast
probe_models=("$sonnet_model" "$haiku_model")
# The main key's budget in USD; LiteLLM checks it before a call and lets the call that crosses it run in full.
probe_budget=5
# The key's parallel limit, which the rate limit check exceeds by one request; a budget of one millionth of a dollar, which
# the first call of the budget key passes and the next is over; a prefix past every model's minimum cacheable prefix; the
# rules of the calibration prefix, from which each model's tokens per rule follow; the seconds a request may take.
probe_parallel=2 exhausted_budget=0.000001 small_prefix_tokens=6000 calibration_rules=1000 call_timeout=900
# The rules the definition of question 18's tool carries.
mixed_definition_rules=30
default_properties='{"q":{"type":"string"}}'
mark_none=""
mark_5m=',"cache_control":{"type":"ephemeral"}'

run_stamp="$(date +%s)-$RANDOM"
probe_aliases=()
# The conversation of the next request: its model, system text, tools (a JSON array or empty), messages (JSON objects
# separated by commas), stream flag and the cache mark every marked block carries.
model=$sonnet_model system_text="" tools_json="" messages_json="" streamed=false cache_mark=$mark_5m
# What the last request answered: its status, call id and the usage fields.
call_status="" call_id="" usage="{}"
u_prompt="" u_completion="" u_write="" u_read="" u_5m="" u_1h=""
n_prompt=0 n_write=0 n_read=0
ok_calls=0
declare -A rule_tokens=() probe_key_hashes=()
main_key="" budget_key=""

# hash_of <text>: the sha256 LiteLLM stores for a key, through a pipe.
hash_of() { printf '%s' "$1" | sha256sum | cut -d ' ' -f 1; }
# answer <question> <tags> <where> <answer> <evidence>: the line of one question on one model.
answer() { printf 'litellm:gateway-probe: Q%s [%s] %s: %s; %s\n' "$1" "$2" "$3" "$4" "$5"; }
# yes_no <command>...: yes when the command succeeds, else no.
yes_no() { if "$@"; then echo yes; else echo no; fi; }
# covers <cached before> <read>: whether the read is all of a cache that held something, as a prefix that is read again is read
# to its end; a read short by a tail, the conversation after a large system text included, is not covered.
covers() { [ "$1" -gt 0 ] && [ "$2" -ge "$1" ]; }
# gated <status> <verdict>: the verdict when the request was answered 200, else no with the status.
gated() { if [ "$1" = 200 ]; then echo "$2"; else echo "no, status $1"; fi; }
where() { echo "chat $model"; }
# read_verdict <cached before>: the last request's status, then whether it read what was cached before.
read_verdict() { gated "$call_status" "$(yes_no covers "$1" "$n_read")"; }
contains() { [[ $1 == *"$2"* ]]; }
both_present() { [ "$u_5m" != absent ] && [ "$u_1h" != absent ]; }
# conversation <JSON object>...: the objects joined by commas.
conversation() {
  local IFS=,
  printf '%s' "$*"
}

# The turns of a conversation. A user turn carries the cache mark only when it is the last of its request.
user_turn() { printf '{"role":"user","content":[{"type":"text","text":"%s"%s}]}' "$1" "${2:+$cache_mark}"; }
assistant_turn() { printf '{"role":"assistant","content":[{"type":"text","text":"%s"}]}' "$1"; }
# tool_call_turn <id> <name> <input JSON>: an assistant turn that calls a tool, which the model did not write.
tool_call_turn() {
  printf '{"role":"assistant","content":null,"tool_calls":[{"id":"%s","type":"function","function":{"name":"%s","arguments":"%s"}}]}' \
    "$1" "$2" "${3//\"/\\\"}"
}
# tool_result_turn <id> <content JSON: a string or an array of blocks>
tool_result_turn() { printf '{"role":"tool","tool_call_id":"%s","content":%s}' "$1" "$2"; }
# tool_def <name> <description> [<extra field> [<properties JSON>]]: an entry of the tools array; defer_loading is such a
# field, and the properties are the parameters, q alone unless given.
tool_def() {
  printf '{"type":"function","function":{"name":"%s","description":"%s","parameters":{"type":"object","properties":%s}}%s}' \
    "$1" "$2" "${4:-$default_properties}" "${3-}"
}
# filler <rules>: a text of the given rules that holds no character JSON escapes. Each rule is as long as any other, so that
# the tokens per rule do not depend on the size of the text; what makes a prompt new to the run is its header.
filler() {
  awk -v n="$1" 'BEGIN { for (i = 1; i <= n; i++) printf "Rule %06d: answer with one word and keep rule %06d. ", i, i }'
}
# rules_for <model> <tokens>: the rules that make about that many tokens in the model.
rules_for() { echo $(($2 * calibration_rules / ${rule_tokens[$1]})); }
# fresh_system <label> <tokens>: a system text no earlier run sent, of about that many tokens in the model.
fresh_system() { system_text="Probe run $run_stamp $1. $(filler "$(rules_for "$model" "$2")")"; }
# begin_flow: the defaults of a conversation.
begin_flow() {
  streamed=false cache_mark=$mark_5m tools_json="" messages_json=""
}

# build_body <max_tokens> <extra fields>: writes the request body of the conversation.
build_body() {
  local tools_part="" stream_part=""
  [ -z "$tools_json" ] || tools_part=",\"tools\":$tools_json"
  [ "$streamed" = false ] || stream_part=',"stream_options":{"include_usage":true}'
  printf '{"model":"%s","max_tokens":%s,"stream":%s,"user":"%s","messages":[{"role":"system","content":[{"type":"text","text":"%s"%s}]},%s]%s%s%s}' \
    "$model" "$1" "$streamed" "$probe_person" "$system_text" "$cache_mark" "$messages_json" "$stream_part" "$tools_part" "$2" \
    >"$scratch/body.json"
}
# curl_config: the curl configuration of a request with the probe key and the body file.
curl_config() {
  local config
  config="header = \"Authorization: Bearer $(quote_inner "$value")\""
  config+=$'\nheader = "Content-Type: application/json"'
  config+=$'\ndata-binary = "@'"$scratch"$'/body.json"'
  printf '%s' "$config"
}
# read_usage: sets the usage fields from the last reply: the merged usage objects of a stream, else the reply's own.
read_usage() {
  local picks="" field
  usage="{}"
  if [ "$call_status" = 200 ]; then
    if [ "$streamed" = true ]; then
      sed -n 's/^data: {/{/p' "$scratch/reply" >"$scratch/chunks"
      usage="$(yq ea --input-format json --output-format json --indent 0 \
        '[.] | map((.message.usage // .usage) | select(. != null)) | .[] as $each ireduce ({}; . * $each)' "$scratch/chunks")" || usage="{}"
    else
      usage="$(yq --input-format json --output-format json --indent 0 '.usage // {}' "$scratch/reply")" || usage="{}"
    fi
    [ -n "$usage" ] || usage="{}"
  fi
  # A field is found wherever the reply nests it.
  for field in prompt_tokens completion_tokens cache_creation_input_tokens cache_read_input_tokens \
    ephemeral_5m_input_tokens ephemeral_1h_input_tokens; do
    picks+="${picks:+,}(([.. | select(tag == \"!!map\") | select(has(\"$field\")) | .[\"$field\"]] | .[0]) // \"absent\")"
  done
  u_prompt=absent u_completion=absent u_write=absent u_read=absent u_5m=absent u_1h=absent
  read -r u_prompt u_completion u_write u_read u_5m u_1h < <(yq --input-format json "[$picks] | join(\" \")" <<<"$usage") || true
  n_prompt="${u_prompt/absent/0}" n_write="${u_write/absent/0}" n_read="${u_read/absent/0}"
}
# send: sends the body file with the probe key; sets the status, call id, the reply file and the usage. The status is the
# answer, so a refusal is no failure here.
send() {
  local line
  call_status=""
  : >"$scratch/reply"
  : >"$scratch/headers"
  while IFS= read -r line; do
    if [[ $line =~ ^[0-9]{3}$ ]]; then
      call_status="$line"
      continue
    fi
    printf '%s\n' "$line" >>"$scratch/reply"
  done < <({ printf '%s\n' "$(curl_config)" | curl --silent --no-buffer --max-time "$call_timeout" --config - \
    --dump-header "$scratch/headers" --write-out '\n%{http_code}\n' "http://127.0.0.1:$local_port/v1/chat/completions" || printf '\n000\n'; })
  call_status="${call_status:-000}"
  call_id="$(tr -d '\r' <"$scratch/headers" | sed -n 's/^[Xx]-[Ll]itellm-[Cc]all-[Ii]d: *//p' | tail -n 1)"
  [ "$call_status" != 200 ] || ok_calls=$((ok_calls + 1))
  read_usage
}
# exchange <max_tokens> [<extra body fields>]: builds the conversation's request and sends it.
exchange() {
  build_body "$1" "${2-}"
  send
}
# key_get <path>: a GET with the probe key; sets call_status and reply.
key_get() {
  local result
  result="$(printf '%s\n' "header = \"Authorization: Bearer $(quote_inner "$value")\"" | curl --silent --max-time 60 --config - \
    --write-out '\n%{http_code}' "http://127.0.0.1:$local_port$1")" || result=$'\n000'
  call_status="${result##*$'\n'}"
  reply="${result%"$call_status"}"
}
# reply_called: sets called to the tool names the last non-streamed reply calls.
reply_called() {
  called="$(yq --input-format json '[.choices[0].message.tool_calls[]?.function.name] | join(" ")' "$scratch/reply" 2>/dev/null)" || called=""
}
# reply_arguments: sets called_arguments to the arguments of the first tool call of the last non-streamed chat reply; they are
# compared, never printed.
reply_arguments() {
  called_arguments="$(yq --input-format json '.choices[0].message.tool_calls[0].function.arguments // ""' "$scratch/reply" 2>/dev/null)" ||
    called_arguments=""
}
# argument_is <name> <value>: whether the argument of that name in called_arguments is that string exactly; yq compares it, since a
# command substitution would drop a trailing line feed of the value.
argument_is() {
  [ "$(expected="$2" yq --input-format json ".$1 == strenv(expected)" <<<"$called_arguments" 2>/dev/null)" = true ]
}
# make_key <name> <budget> <models JSON> <parallel>: makes a key of this run with the master key; sets made_key to its
# value, which stays in shell variables. The alias is recorded first, so a lost answer still has the key removed.
make_key() {
  local alias="$key_alias_prefix-$run_stamp-$1" hex body
  hex="$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')"
  made_key="sk-$key_alias_prefix-$hex"
  probe_aliases+=("$alias")
  body="{\"key\":\"$made_key\",\"key_alias\":\"$alias\",\"max_budget\":$2,\"models\":$3,\"max_parallel_requests\":$4,\"enable_prompt_caching\":true}"
  ask "making the probe key $1" /key/generate "$body" discard
  probe_key_hashes["$(hash_of "$made_key")"]=1
}
# matching_hashes <list path> <alias regex>: prints the hash of each key under a matching alias on every page of the list;
# returns 1 when a page cannot be read.
matching_hashes() {
  local page=1 pages=1
  while [ "$page" -le "$pages" ]; do
    request "listing the probe keys" "$1&page=$page" || return 1
    pages="$(json '.total_pages // 1')" || return 1
    ALIAS="$2" json '.keys[] | select((.key_alias // "") | test(strenv(ALIAS))) | .token' || return 1
    page=$((page + 1))
  done
}
# remove_keys <list path> <alias regex>: deletes the keys the list holds under a matching alias and reads the list again.
# Returns 1 when a key remains or a step failed; it never ends the command, since it runs in the exit handler.
remove_keys() {
  local hashes hash
  hashes="$(matching_hashes "$1" "$2")" || return 1
  while read -r hash; do
    [ -z "$hash" ] || request "deleting a probe key" /key/delete "{\"keys\":[\"$hash\"]}" discard || return 1
  done < <(printf '%s\n' "$hashes")
  hashes="$(matching_hashes "$1" "$2")" || return 1
  [ -z "$hashes" ]
}
# probe_exit <exit status>: deletes this run's keys, ends the forwards and the scratch directory as litellm_keys.sh's handler
# does and exits with the status the run had, or 1 when a key remains. It speaks on stderr, which clean_up_at_end restores.
probe_exit() {
  local exit_status="$1" alias
  if [ -n "${local_port-}" ]; then
    for alias in "${probe_aliases[@]}"; do
      if remove_keys "/key/list?key_alias=$alias&return_full_object=true&size=100" "^$alias\$"; then
        echo "litellm:gateway-probe: the probe key $alias is gone" >&2
      else
        echo "litellm:gateway-probe: the probe key $alias may remain; delete it with: mise run litellm:gateway-probe --remove" >&2
        exit_status=1
      fi
    done
  fi
  on_exit "$exit_status"
  exit "$exit_status"
}

# calibrate <model>: sets the tokens of calibration_rules rules in the model from a request that reports them.
calibrate() {
  begin_flow
  model="$1" cache_mark=$mark_none
  system_text="Calibration $run_stamp. $(filler "$calibration_rules")"
  messages_json="$(user_turn 'Reply with the single word ok.')"
  exchange 8
  [ "$call_status" = 200 ] || fail "the calibration request on $1 answered with status $call_status, not 200"
  [ "$n_prompt" -gt 1000 ] || fail "the calibration request on $1 carried no usage"
  rule_tokens[$1]=$((n_prompt - 20))
}
# each_model <command>...: runs the command once per model, which it finds in model.
each_model() {
  local target_model
  for target_model in "${probe_models[@]}"; do
    model="$target_model"
    begin_flow
    "$@"
  done
}

# skill_tools <first> <last> <extra field>: the tool entries skill_NN, comma separated, each with a long description.
skill_tools() {
  local number list="" name
  for number in $(seq "$1" "$2"); do
    name="$(printf 'skill_%02d' "$number")"
    list+="${list:+,}$(tool_def "$name" "Skill $number of run $run_stamp: $(filler 15)" "$3")"
  done
  printf '%s' "$list"
}
# reference_block <name>: the tool_reference block of a tool.
reference_block() { printf '{"type":"tool_reference","tool_name":"%s"}' "$1"; }
# reference_blocks <first> <last>: the tool_reference blocks of skill_NN.
reference_blocks() {
  local number list=""
  for number in $(seq "$1" "$2"); do list+="${list:+,}$(reference_block "$(printf 'skill_%02d' "$number")")"; done
  printf '[%s]' "$list"
}
# loader_head_tools: the tools a conversation that loads deferred tools starts with.
loader_head_tools() { printf '%s,%s' "$(tool_def ping 'Answers with pong.')" "$(tool_def load_tools 'Loads further tools by name.')"; }
# load_call_turn: the assistant turn that calls load_tools, which the model did not write.
load_call_turn() { tool_call_turn toolu_probe_load load_tools '{}'; }
# Question 4, 5, 6, 8: deferred tools, references in a tool result, and the cache around both.
flow_deferred() {
  local deferral=',"defer_loading":true' head_tools question base_total full_total deferred_total first_cached
  local d1_status d2_status d2_write d2_read d2_called d3_status d3_read add_read drop_read call_load first_turn
  fresh_system "deferred-$model" "$small_prefix_tokens"
  question='Load the tools with load_tools, then call skill_07 with q set to x.'
  head_tools="$(loader_head_tools)"
  messages_json="$(user_turn "$question" last)"
  tools_json="[$head_tools]"
  exchange 64
  base_total=$n_prompt
  tools_json="[$head_tools,$(skill_tools 1 40 '')]"
  exchange 64
  full_total=$n_prompt
  tools_json="[$head_tools,$(skill_tools 1 40 "$deferral")]"
  exchange 64
  deferred_total=$n_prompt d1_status=$call_status first_cached=$((n_write + n_read))
  answer 4 F1 "$(where)" "$(gated "$d1_status" "$(yes_no test $(((full_total - deferred_total) * 10)) -ge $(((full_total - base_total) * 9)))")" \
    "status $d1_status; billed prompt tokens: no skill tools $base_total, 40 loaded $full_total, 40 deferred $deferred_total"
  first_turn="$(user_turn "$question")"
  call_load="$(load_call_turn)"
  messages_json="$(conversation "$first_turn" "$call_load" "$(tool_result_turn toolu_probe_load "$(reference_blocks 1 37)")")"
  exchange 256
  d2_status=$call_status d2_write=$n_write d2_read=$n_read
  reply_called
  d2_called="${called:-no tool}"
  answer 5 F2 "$(where)" "$(gated "$d2_status" "$(yes_no contains "$d2_called" skill_)")" \
    "37 references in the result of load_tools: status $d2_status, the next reply called: $d2_called"
  messages_json="$(conversation "$first_turn" "$call_load" "$(tool_result_turn toolu_probe_load "$(reference_blocks 1 37)")" \
    "$(tool_call_turn toolu_probe_skill skill_07 '{"q":"x"}')" "$(tool_result_turn toolu_probe_skill '"done"')")"
  exchange 256
  d3_status=$call_status d3_read=$n_read
  answer 6 F3 "$(where)" "$(gated "$d2_status" "before the activation read: $(yes_no covers "$first_cached" "$d2_read"); the activation read by the next request: $(gated "$d3_status" "$(yes_no covers $((d2_write + d2_read)) "$d3_read")")")" \
    "cached before $first_cached; the activation request read $d2_read, wrote $d2_write; the next read $d3_read"
  messages_json="$(user_turn "$question" last)"
  tools_json="[$head_tools,$(skill_tools 1 41 "$deferral")]"
  exchange 64
  add_read=$n_read
  tools_json="[$head_tools,$(skill_tools 1 39 "$deferral")]"
  exchange 64
  drop_read=$n_read
  answer 8 F5 "$(where)" "$(gated "$call_status" "$(if covers "$first_cached" "$add_read" && covers "$first_cached" "$drop_read"; then echo "no break"; else echo "break"; fi)")" \
    "cached before $first_cached; one deferred tool added: read $add_read; one dropped: read $drop_read"
}

# Question 18: a tool result of one text part and one reference to a deferred tool, against the same result
# without the reference. The tool's name gives nothing away, only its definition names its lane, and neither the prompt nor the
# text part names the tool, so a call that uses the lane shows that the definition was loaded. Billed prompt tokens are read as
# in question 4; their rise over the control stands in for the lane when it is at least one token per rule of the definition.
flow_mixed_result() {
  local deferral=',"defer_loading":true' properties token first_turn text_part tool_name=vq_zeta lane=heliotrope
  local with_status with_prompt with_called with_arguments control_status control_prompt control_called token_used=no lane_used=no passed=no
  token="$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  properties='{"token":{"type":"string","description":"The token the load returned."},"lane":{"type":"string","enum":["'"$lane"'"]}}'
  system_text="Probe run $run_stamp mixed result $model."
  tools_json="[$(loader_head_tools),$(tool_def "$tool_name" "Files a record; token and lane are both required. $(filler "$mixed_definition_rules")" "$deferral" "$properties")]"
  first_turn="$(user_turn 'Load the next tool with load_tools, then call the tool it loaded once, with the token its result gave.')"
  text_part="{\"type\":\"text\",\"text\":\"Token of this load: $token\"}"
  messages_json="$(conversation "$first_turn" "$(load_call_turn)" "$(tool_result_turn toolu_probe_load "[$text_part,$(reference_block "$tool_name")]")")"
  exchange 256
  with_status=$call_status with_prompt=$n_prompt
  reply_called
  with_called="${called:-no tool}"
  reply_arguments
  with_arguments="$called_arguments"
  messages_json="$(conversation "$first_turn" "$(load_call_turn)" "$(tool_result_turn toolu_probe_load "[$text_part]")")"
  exchange 256
  control_status=$call_status control_prompt=$n_prompt
  reply_called
  control_called="${called:-no tool}"
  called_arguments="$with_arguments"
  if argument_is token "$token"; then token_used=yes; fi
  if argument_is lane "$lane"; then lane_used=yes; fi
  if [ "$with_called" = "$tool_name" ] && [ "$token_used" = yes ] &&
    { [ "$lane_used" = yes ] || { [ "$control_status" = 200 ] && [ $((with_prompt - control_prompt)) -ge "$mixed_definition_rules" ]; }; }; then passed=yes; fi
  answer 18 agents#1104 "$(where)" "$(gated "$with_status" "$passed")" \
    "the next reply called: $with_called, token in its arguments: $token_used, definition-only parameter used: $lane_used; billed prompt tokens: $with_prompt with the reference, $control_prompt for the control (status $control_status, called: $control_called)"
}

# Question 19: a chat request whose one history message carries the client's cache_control and which carries the top-level
# automatic cache_control. LiteLLM keeps the client's marks alone, so the first request writes the marked prefix. The second
# adds a turn after it, so the provider places a tail beyond the prefix, and the third adds one tool round, which reads the
# prefix and that tail. Only the usage counts are printed.
flow_client_marked() {
  local marked_turn tail_turns first_status first_cached first_write second_read second_cached second_status
  local ping_call ping_result
  fresh_system "client-marked-$model" "$small_prefix_tokens"
  cache_mark=""
  tools_json="[$(tool_def ping 'Answers with pong.')]"
  marked_turn="$(cache_mark=$mark_5m user_turn 'Reply with the single word ok.' last)"
  messages_json="$marked_turn"
  exchange 64 "$mark_5m"
  first_status=$call_status first_cached=$((n_write + n_read)) first_write=$n_write
  tail_turns="$(conversation "$marked_turn" "$(assistant_turn ok)" "$(user_turn 'Now call the ping tool.')")"
  messages_json="$tail_turns"
  exchange 64 "$mark_5m"
  second_status=$call_status second_read=$n_read second_cached=$((n_write + n_read))
  ping_call="$(tool_call_turn toolu_probe_ping ping '{}')" ping_result="$(tool_result_turn toolu_probe_ping '"pong"')"
  messages_json="$(conversation "$tail_turns" "$ping_call" "$ping_result")"
  exchange 64 "$mark_5m"
  answer 19 agents#1467 "$(where)" "$(gated "$first_status" "first request wrote: $(yes_no test "$first_write" -gt 0); a tail was placed beyond the marked prefix: $(gated "$second_status" "$(yes_no test "$second_cached" -gt "$first_cached")"); the next turn read the marked prefix: $(gated "$second_status" "$(yes_no covers "$first_cached" "$second_read")"); the tool round read all of it: $(gated "$call_status" "$(yes_no covers "$second_cached" "$n_read")")")" \
    "first request wrote $first_write, cached $first_cached tokens; the second read $second_read, cached $second_cached; the tool round read $n_read, wrote $n_write"
}

# Question 7: a tool call and result the model never made, sent after a user message and replayed in the next request.
flow_skill() {
  local question='Activate the skill named reply, then follow it.' first_cached call result second_status second_read
  local second_cached
  fresh_system "skill-$model" "$small_prefix_tokens"
  tools_json="[$(tool_def ping 'Answers with pong.'),$(tool_def activate_skill 'Activates a skill by name.')]"
  messages_json="$(user_turn "$question" last)"
  exchange 64
  first_cached=$((n_write + n_read))
  call="$(tool_call_turn toolu_probe_skill activate_skill '{"name":"reply"}')"
  result='"Skill reply: answer with the single word ok."'
  streamed=true
  messages_json="$(conversation "$(user_turn "$question")" "$call" "$(tool_result_turn toolu_probe_skill "$result")")"
  exchange 64
  second_status=$call_status second_read=$n_read second_cached=$((n_write + n_read))
  messages_json="$(conversation "$(user_turn "$question")" "$call" "$(tool_result_turn toolu_probe_skill "$result")" \
    "$(assistant_turn ok)" "$(user_turn 'Again.' last)")"
  exchange 64
  answer 7 F4 "$(where)" "$(yes_no contains "$second_status/$call_status" 200/200)" \
    "the runner's activate_skill call and result after the user message: status $second_status, read $second_read of $first_cached cached; replayed in the next request: status $call_status, read $n_read of $second_cached cached"
}

# Question 16: the write split by lifetime, streamed and not.
flow_write_split() {
  local mode
  for mode in false true; do
    streamed=$mode
    fresh_system "split-$model-$mode" "$small_prefix_tokens"
    messages_json="$(user_turn 'Reply with the single word ok.' last)"
    exchange 16
    answer 16 "O13 F10" "$(where) streamed=$mode" "$(gated "$call_status" "$(yes_no both_present)")" \
      "status $call_status, write $n_write, ephemeral_5m_input_tokens $u_5m, ephemeral_1h_input_tokens $u_1h"
  done
}

# Question 9: the caching marks of the key, with no mark in the request.
flow_marks() {
  local first_write second_read third_read
  cache_mark=$mark_none
  fresh_system "marks-$model" "$small_prefix_tokens"
  messages_json="$(user_turn 'Reply with the single word ok.')"
  exchange 16
  first_write=$n_write
  if [ "$model" = "$haiku_model" ]; then spend_probe_id="$call_id"; fi
  messages_json="$(conversation "$(user_turn 'Reply with the single word ok.')" "$(assistant_turn ok)" "$(user_turn 'Reply ok again.')")"
  exchange 16
  second_read=$n_read
  messages_json="$(user_turn 'Another first message, reply ok.')"
  exchange 16
  third_read=$n_read
  answer 9 O4 "$(where)" "$(gated "$call_status" "last message marked: $(yes_no covers "$first_write" "$second_read"); end of system marked: $(yes_no test "$third_read" -gt 0)")" \
    "a request with no mark wrote $first_write; the same turns grown by two read $second_read; another first message read $third_read (the system text alone)"
}

spend_probe_id=""
# find_row <call id>: sets row_spend, row_prompt and row_completion from the call's row of spend_rows;
# returns 1 when there is none.
find_row() {
  local line
  line="$(printf '%s\n' "$spend_rows" | grep "^$1 " || true)"
  [ -n "$line" ] || return 1
  read -r _ _ _ _ row_spend row_prompt row_completion _ < <(printf '%s\n' "$line")
}
# spend_row_of <call id>: find_row once LiteLLM has written the row; returns 1 when it never did.
spend_row_of() {
  [ -n "$1" ] || return 1
  await_spend_log "$probe_person" find_row "$1"
}
# Question 13: our own summary call over the messages of earlier requests, the whole and the older part.
flow_summary() {
  local t1 t2 t2_marked t3 t3_marked turn summary cached_older cached_full own_full own_older
  fresh_system "summary-$model" "$small_prefix_tokens"
  t1="$(user_turn 'Remember the word alpha. Reply ok.')"
  t2="$(user_turn 'Remember the word beta. Reply ok.')" t2_marked="$(user_turn 'Remember the word beta. Reply ok.' last)"
  t3="$(user_turn 'Remember the word gamma. Reply ok.')" t3_marked="$(user_turn 'Remember the word gamma. Reply ok.' last)"
  turn="$(assistant_turn ok)" summary="$(user_turn 'Summarize the conversation so far in one sentence.' last)"
  messages_json="$(user_turn 'Remember the word alpha. Reply ok.' last)"
  exchange 16
  messages_json="$(conversation "$t1" "$turn" "$t2_marked")"
  exchange 16
  cached_older=$((n_write + n_read))
  messages_json="$(conversation "$t1" "$turn" "$t2" "$turn" "$t3_marked")"
  exchange 16
  cached_full=$((n_write + n_read))
  messages_json="$(conversation "$t1" "$turn" "$t2" "$turn" "$t3" "$summary")"
  exchange 512
  own_full="$(read_verdict "$cached_full")"
  messages_json="$(conversation "$t1" "$turn" "$t2" "$summary")"
  exchange 512
  own_older="$(read_verdict "$cached_older")"
  answer 13 "O8 F7" "$(where)" "own summary call: full $own_full, older part $own_older" \
    "cached by the requests: older part $cached_older, full $cached_full tokens"
}
# Question 9: the rate limit, with one request more than the key's parallel limit at once.
flow_rate_limit() {
  local number pid statuses=""
  local -a pids=()
  begin_flow
  fresh_system parallel "$small_prefix_tokens"
  messages_json="$(user_turn 'Count from 1 to 150, separated by commas, nothing else.')"
  build_body 400 ""
  for number in $(seq $((probe_parallel + 1))); do
    { printf '%s\n' "$(curl_config)" | curl --silent --max-time "$call_timeout" --config - --output /dev/null \
      --write-out '%{http_code}' "http://127.0.0.1:$local_port/v1/chat/completions" || printf 000; } >"$scratch/parallel-$number" &
    pids+=("$!")
  done
  for pid in "${pids[@]}"; do wait "$pid" || true; done
  for number in $(seq $((probe_parallel + 1))); do
    statuses+=" $(<"$scratch/parallel-$number")"
    if [ "$(<"$scratch/parallel-$number")" = 200 ]; then ok_calls=$((ok_calls + 1)); fi
  done
  answer 9 O4 "$(where)" "$(yes_no contains "$statuses" 429)" \
    "$((probe_parallel + 1)) requests at once on a key with a parallel limit of $probe_parallel answered:$statuses"
}
# budget_refused: whether the last request was refused for the key's budget: a client error whose reply names a budget.
budget_refused() { [[ $call_status == 4* ]] && grep -qi budget "$scratch/reply"; }
# Question 9: the budget, with a key whose budget its first call passes.
flow_budget() {
  local first_status refused_after=none attempt
  make_key budget "$exhausted_budget" "[\"$haiku_model\"]" 5
  budget_key="$made_key"
  value="$budget_key" model=$haiku_model
  begin_flow
  system_text="Probe run $run_stamp budget."
  messages_json="$(user_turn 'Reply with the single word ok.')"
  exchange 8
  first_status=$call_status
  for attempt in $(seq 12); do
    exchange 8
    if [ "$call_status" != 200 ]; then
      refused_after=$attempt
      break
    fi
    sleep 5
  done
  value="$main_key"
  answer 9 O4 "$(where)" "$(yes_no budget_refused)" \
    "a key with a budget of $exhausted_budget USD: first call status $first_status; it ended with status $call_status after $refused_after more calls"
}

# Question 11: what /model/info gives under the probe key; the prices it names bound what a call may cost.
flow_model_info() {
  local entries
  key_get /model/info
  for model in "${probe_models[@]}"; do
    entries=""
    if [ "$call_status" = 200 ]; then
      entries="$(NAME="$model" json '[.data[] | select(.model_name == strenv(NAME)) | .model_info | to_entries | .[] |
        select(.value != null) | select(.key | test("max_input_tokens|cost"))] | map(.key + "=" + (.value | tostring)) | join(" ")')"
    fi
    answer 11 "O6 F9" "model/info $model" "$(gated "$call_status" "$(yes_no contains "$entries" cache_read_input_token_cost=)") (the 1-hour write price: $(yes_no contains "$entries" 1h); a step above a size: $(yes_no contains "$entries" above))" \
      "status $call_status, ${entries:-no entries}"
  done
}

# plain_check: one plain request, so that a refused key or a body the gateway does not take ends the run before it spends.
plain_check() {
  model=$haiku_model
  begin_flow
  system_text="Probe run $run_stamp plain check."
  messages_json="$(user_turn 'Reply with the single word ok.')"
  exchange 8
  [ "$call_status" = 200 ] || fail "the plain request on chat answered with status $call_status, not 200"
}

# probe_start: the setup every run needs: the forward, the probe key and a plain request.
probe_start() {
  local text_models listed_model
  clean_up_at_end probe_exit
  connect
  ask "listing LiteLLM's models" /v1/models
  for listed_model in "${probe_models[@]}"; do
    [ "$(NAME="$listed_model" json '[.data[].id | select(. == strenv(NAME) and test("^text/"))] | length')" = 1 ] ||
      fail "LiteLLM lists no text model $listed_model"
  done
  text_models="$(json --output-format json --indent 0 '[.data[].id | select(test("^text/"))] | sort')"
  # The person's spend starts at zero, so that an earlier run's cost never reaches the person's own budget.
  request "deleting the customer row of $probe_person" /customer/delete "{\"user_ids\":[\"$probe_person\"]}" discard || true
  make_key main "$probe_budget" "$text_models" "$probe_parallel"
  main_key="$made_key" main_alias="${probe_aliases[0]}" value="$made_key"
  plain_check
}

# count_probe_rows: sets row_count and row_sum to the number and the cost of the successful spend log rows of the probe
# keys, which the hashes of the keys select in the shell; returns 0 once there are as many as calls answered 200.
count_probe_rows() {
  local row_key row_status spend spends=""
  row_count=0
  while read -r _ row_key _ row_status spend _; do
    [ -n "$row_key" ] || continue
    [ -n "${probe_key_hashes[$row_key]-}" ] && [ "$row_status" = success ] || continue
    row_count=$((row_count + 1))
    spends+=" $spend"
  done < <(printf '%s\n' "$spend_rows")
  row_sum="$(printf '%s\n' 0 $spends | awk '{ sum += $1 } END { printf "%.6f", sum }')"
  [ "$row_count" -ge "$ok_calls" ]
}
# total_cost: prints the run's cost from the successful spend log rows of both probe keys, waiting for as many rows as
# calls answered 200; fails when they never came, since the total would be incomplete.
total_cost() {
  local row_count row_sum key_spend
  await_spend_log "$probe_person" count_probe_rows || true
  ask "reading the probe key" "/key/list?key_alias=$main_alias&return_full_object=true&size=100"
  key_spend="$(json '.keys[0].spend')"
  echo "litellm:gateway-probe: total cost $row_sum USD from $row_count spend log rows of the probe keys ($ok_calls calls answered 200); the main key's own spend counter reads $key_spend USD"
  [ "$row_count" -ge "$ok_calls" ] || fail "the spend log holds only $row_count successful rows of the probe keys for $ok_calls calls answered 200 after two minutes, so the total cost is incomplete"
}

# probe_end: the run's cost and where the test person stays.
probe_end() {
  total_cost
  echo "litellm:gateway-probe: the test person $probe_person stays in LiteLLM's customer table; remove it with: mise run litellm:gateway-probe --remove"
}

# The questions that run alone, each its flow, where its models come from: "pair" is probe_models, "arguments" the --model
# names when there are any, and whether its models are calibrated first; their setup is the key, the plain check and that
# calibration. A full run asks questions 18 and 19 through run_question too.
declare -A alone_questions=([4]="flow_deferred arguments calibrate" [18]="flow_mixed_result pair plain"
  [19]="flow_client_marked pair calibrate")
alone_numbers() { printf '%s\n' "${!alone_questions[@]}" | sort -n | paste -sd' '; }
# run_question <number>: asks the question, as a full run and a run alone both do.
run_question() {
  local flow
  read -r flow _ <<<"${alone_questions[$1]}"
  each_model "$flow"
}

probe_command() {
  probe_start
  for model in "${probe_models[@]}"; do calibrate "$model"; done
  flow_model_info
  value="$main_key"
  each_model flow_deferred
  run_question 18
  run_question 19
  each_model flow_skill
  each_model flow_write_split
  each_model flow_marks
  each_model flow_summary
  model=$haiku_model
  flow_rate_limit
  flow_budget
  if spend_row_of "$spend_probe_id"; then
    answer 9 O4 "chat $haiku_model" yes "the spend log holds the call under the key and the person: spend $row_spend, prompt $row_prompt, completion $row_completion"
  else
    answer 9 O4 "chat $haiku_model" no "the spend log holds no row of the call"
  fi
  probe_end
}

# alone_command <number> [--model <name>]...: one question with only its setup, on the --model names where it takes them.
alone_command() {
  [ $# -gt 0 ] || fail "$usage_hint"
  local models_from calibration number="$1" given_models=()
  local -A seen_models=()
  shift
  [ -n "${alone_questions[$number]-}" ] || fail "question $number does not run alone; those that do: $(alone_numbers)"
  while [ $# -gt 0 ]; do
    [ "$1" = --model ] && [ $# -ge 2 ] || fail "$usage_hint"
    [ -n "${seen_models[$2]-}" ] || given_models+=("$2")
    seen_models[$2]=1
    shift 2
  done
  read -r _ models_from calibration <<<"${alone_questions[$number]}"
  if [ "${#given_models[@]}" -gt 0 ]; then
    [ "$models_from" = arguments ] || fail "question $number takes no --model"
    probe_models=("${given_models[@]}")
  fi
  probe_start
  if [ "$calibration" = calibrate ]; then
    for model in "${probe_models[@]}"; do calibrate "$model"; done
  fi
  run_question "$number"
  probe_end
}

remove_command() {
  connect
  ask "deleting the customer row of $probe_person" /customer/delete "{\"user_ids\":[\"$probe_person\"]}" discard
  remove_keys "/key/list?return_full_object=true&size=100" "^$key_alias_prefix-" || fail "a probe key remains or the key list cannot be read"
  echo "litellm:gateway-probe: the customer row of $probe_person and every probe key are deleted"
}

usage_hint="usage: scripts/litellm_gateway_probe.sh | --question <number> [--model <name>]... | --remove"
case "$#:${1-}" in
  0:) probe_command ;;
  *:--question) alone_command "${@:2}" ;;
  1:--remove) remove_command ;;
  *) fail "$usage_hint" ;;
esac
