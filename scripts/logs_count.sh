#!/usr/bin/env bash
# The one way an agent reads live log events: only counts and code values of one named event of one namespace over a
# window, through Loki's instant query endpoint behind the API server's Service proxy. Every query aggregates inside
# Loki, so no line and no value that fails VALUE_PATTERN leaves it; a field value becomes `other` or `absent` before
# the aggregation. The command sends only the GET below and prints only from a `vector` result.
# Usage: scripts/logs_count.sh <namespace> --from <RFC 3339 UTC> --to <RFC 3339 UTC> <event>
#          [--where <field>=<code>]... [--by <field>]... [--number <field>]...
# An option takes its value as the next argument, never after an equals sign. The window reaches back only as far as
# Loki keeps lines; a window in the future counts nothing.
# Needs LOGLINE_TAG, the tag of logline whose standard.json names the event pattern and the refused fields.
set -euo pipefail
# The checks below are ASCII ranges; a locale would let [A-Za-z] match umlauts.
export LC_ALL=C

fail() { echo "logs:count: $1" >&2; exit 1; }

export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"
[ -n "${LOGLINE_TAG:-}" ] || fail "LOGLINE_TAG is not set; run this through mise run logs:count"

readonly value_class='[A-Za-z0-9._:/+-]'
readonly value_pattern="^${value_class}{1,40}\$"
readonly field_pattern='^[a-z][a-z0-9]*(_[a-z0-9]+)*$'
readonly namespace_pattern='^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$'
readonly time_pattern='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
readonly number_pattern='^-?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?$|^NaN$|^[+-]?Inf$'
# The stream labels Alloy sets, and the event the first argument names, which no field may shadow.
readonly reserved_names=(namespace pod container event)
readonly distinct_value_limit=20
readonly by_limit=2
readonly proxy_path=/api/v1/namespaces/loki/services/loki:3100/proxy/loki/api/v1/query

namespace="" event="" from="" to=""
where_fields=() where_codes=() by_fields=() number_fields=()
while [ $# -gt 0 ]; do
  case "$1" in
    --from | --to | --where | --by | --number)
      [ $# -ge 2 ] || fail "argument: $1 needs a value"
      case "$1" in
        --from) [ -z "$from" ] || fail "argument: --from is given twice"; from="$2" ;;
        --to) [ -z "$to" ] || fail "argument: --to is given twice"; to="$2" ;;
        --where)
          [[ "$2" == ?*=* ]] || fail "argument: --where takes <field>=<code>"
          where_fields+=("${2%%=*}") where_codes+=("${2#*=}") ;;
        --by) by_fields+=("$2") ;;
        --number) number_fields+=("$2") ;;
      esac
      shift 2 ;;
    --*=*)
      fail "argument: $1: an option takes its value as the next argument, not after an equals sign" ;;
    --*) fail "argument: $1 is no option" ;;
    *)
      if [ -z "$namespace" ]; then namespace="$1"
      elif [ -z "$event" ]; then event="$1"
      else fail "argument: more than the namespace and the event"; fi
      shift ;;
  esac
done
[ -n "$namespace" ] && [ -n "$event" ] && [ -n "$from" ] && [ -n "$to" ] ||
  fail "usage: mise run logs:count <namespace> --from <time> --to <time> <event> [--where <field>=<code>]... [--by <field>]... [--number <field>]... (an option takes its value as the next argument; the window reaches back only as far as Loki keeps lines)"

# The event pattern and the refused fields are logline's, read at the pinned tag and never copied.
standard="$(curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 --max-time 30 \
  "https://raw.githubusercontent.com/overnightworks/logline/${LOGLINE_TAG}/src/logline/standard.json" 2>/dev/null)" ||
  fail "step standard: logline's standard.json at $LOGLINE_TAG could not be fetched"
event_pattern="$(jq -er '.event_name_pattern | select(type == "string" and length > 0)' <<<"$standard" 2>/dev/null)" ||
  fail "step standard: standard.json at $LOGLINE_TAG holds no event_name_pattern"
refused_names="$(jq -er '[.denied_field_names[], (.shared_fields | to_entries[] | select(.value.class == "person") | .key)]
  | select(length > 0) | .[]' <<<"$standard" 2>/dev/null)" ||
  fail "step standard: standard.json at $LOGLINE_TAG holds no denied_field_names or person shared_fields"
refused_suffixes="$(jq -er '.denied_field_suffixes | select(length > 0) | .[]' <<<"$standard" 2>/dev/null)" ||
  fail "step standard: standard.json at $LOGLINE_TAG holds no denied_field_suffixes"

[[ "$namespace" =~ $namespace_pattern ]] || fail "namespace: '$namespace' is no namespace name"
[[ "$event" =~ $event_pattern ]] || fail "event: '$event' does not match logline's event name pattern"
# The event sits inside two LogQL string literals, so no pattern of logline's may let a quote or backslash through.
[[ "$event" != *[\"\\]* ]] || fail "event: '$event' holds a quote or a backslash"

# check_field <option> <name>: a snake_case field that no list refuses.
check_field() {
  local option="$1" name="$2" refused
  [[ "$name" =~ $field_pattern ]] || fail "$option: '$name' is no snake_case field name"
  for refused in "${reserved_names[@]}"; do
    [ "$name" != "$refused" ] || fail "$option: field $name is refused as a stream label or the event"
  done
  while IFS= read -r refused; do
    [ "$name" != "$refused" ] || fail "$option: field $name is refused by logline's lists of person and denied fields"
  done <<<"$refused_names"
  while IFS= read -r refused; do
    [[ "$name" != *"$refused" ]] || fail "$option: field $name is refused by logline's denied suffix $refused"
  done <<<"$refused_suffixes"
}
# each_field_once <option> <name>...: no field twice in one option.
each_field_once() {
  local option="$1" name
  declare -A seen=()
  shift
  for name in "$@"; do
    [ -z "${seen[$name]:-}" ] || fail "$option: field $name is given twice"
    seen[$name]=1
  done
}
for index in "${!where_fields[@]}"; do
  check_field --where "${where_fields[$index]}"
  [[ "${where_codes[$index]}" =~ $value_pattern ]] ||
    fail "--where: the value of ${where_fields[$index]} is no code of 1 to 40 characters from ${value_class}"
done
for name in "${by_fields[@]}"; do check_field --by "$name"; done
for name in "${number_fields[@]}"; do check_field --number "$name"; done
each_field_once --where "${where_fields[@]}"
each_field_once --by "${by_fields[@]}"
each_field_once --number "${number_fields[@]}"
for name in "${number_fields[@]}"; do
  [[ " ${by_fields[*]} " != *" $name "* ]] || fail "--number: field $name is also a --by field"
done
[ "${#by_fields[@]}" -le "$by_limit" ] || fail "--by: at most $by_limit fields"

# epoch_of <option> <time>: the seconds since the epoch of an RFC 3339 UTC time.
epoch_of() {
  local option="$1" text="$2" seconds
  [[ "$text" =~ $time_pattern ]] || fail "$option: '$text' is no RFC 3339 UTC time like 2026-11-28T03:13:00Z"
  seconds="$(date -u -d "$text" +%s 2>/dev/null)" || fail "$option: '$text' is no date"
  echo "$seconds"
}
from_epoch="$(epoch_of --from "$from")"
to_epoch="$(epoch_of --to "$to")"
[ "$from_epoch" -lt "$to_epoch" ] || fail "--from must be before --to"
window="$((to_epoch - from_epoch))s"

# The pipeline of every query: only JSON lines of the event, with the named fields as labels.
extraction='json event="event"'
for name in $(printf '%s\n' "${where_fields[@]}" "${by_fields[@]}" "${number_fields[@]}" | sort -u); do
  extraction+=", $name=\"$name\""
done
pipeline="{namespace=\"$namespace\"} |= \"$event\" | $extraction | __error__=\"\" | event=\"$event\""
for index in "${!where_fields[@]}"; do
  pipeline+=" | ${where_fields[$index]}=\"${where_codes[$index]}\""
done
# A group value that fails the pattern becomes `other` and a missing one `absent`, before any aggregation.
bucketing=""
for name in "${by_fields[@]}"; do
  bucketing+="${bucketing:+,} $name=\`{{ if eq .$name \"\" }}absent{{ else if eq (regexReplaceAllLiteral \"$value_pattern\" .$name \"\") \"\" }}{{ .$name }}{{ else }}other{{ end }}\`"
done
[ -z "$bucketing" ] || bucketing=" | label_format$bucketing"
grouping=event
for name in "${by_fields[@]}"; do grouping+=", $name"; done
by_json="$(jq -cn '$ARGS.positional' --args "${by_fields[@]}")"

# query_loki <step> <expression> [<group labels as JSON>]: one line `<group values>|<value>` per series of the vector,
# group values separated by spaces; a failure names the step and prints nothing of the answer.
query_loki() {
  local step="$1" encoded response
  encoded="$(jq -rn --arg query "$2" '$query | @uri')"
  response="$(kubectl get --raw "${proxy_path}?query=${encoded}&time=${to_epoch}" 2>/dev/null)" ||
    fail "step $step: Loki's instant query through the API server's proxy did not answer"
  jq -r --argjson by "${3:-$by_json}" --arg value "$value_pattern" --arg number "$number_pattern" '
    def row:
      .metric as $metric | [$by[] | $metric[.]] as $group
      | if ($group | all(type == "string" and test($value))) and (.value[1] | test($number))
        then ($group | join(" ")) + "|" + .value[1] else error("row") end;
    if .status == "success" and .data.resultType == "vector" then .data.result[] | row else error("answer") end
  ' <<<"$response" 2>/dev/null || fail "step $step: Loki's answer is no vector of group values and numbers"
}

declare -A results=()
# collect <prefix> <step> <expression>: results[<prefix>|<group>] is the value of each series of the answer.
collect() {
  local rows row
  rows="$(query_loki "$2" "$3")" || exit 1
  while IFS= read -r row; do
    [ -z "$row" ] || results["$1|${row%|*}"]="${row##*|}"
  done <<<"$rows"
}

# The first query bounds what the second prints: a field with many values is no code list.
for name in "${by_fields[@]}"; do
  rows="$(query_loki "distinct values of $name" \
    "count(sum by ($name) (count_over_time(${pipeline} | $name =~ \"${value_class}{1,40}\" [${window}])))" '[]')" || exit 1
  distinct="${rows##*|}"
  [ -z "$distinct" ] || [ "${distinct%%.*}" -le "$distinct_value_limit" ] ||
    fail "--by: field $name has $distinct distinct values in the window, more than $distinct_value_limit; filter with --where"
done

collect count count "sum by ($grouping) (count_over_time(${pipeline}${bucketing} [${window}]))"
for name in "${number_fields[@]}"; do
  numeric="${pipeline} | $name =~ \"-?[0-9]+([.][0-9]+)?\"${bucketing}"
  unwrapped="${numeric} | unwrap $name | __error__=\"\""
  collect "$name.count" "$name count" "sum by ($grouping) (count_over_time(${numeric} [${window}]))"
  collect "$name.sum" "$name sum" "sum by ($grouping) (sum_over_time(${unwrapped} [${window}]))"
  collect "$name.median" "$name median" "quantile_over_time(0.5, ${unwrapped} [${window}]) by ($grouping)"
  collect "$name.p95" "$name p95" "quantile_over_time(0.95, ${unwrapped} [${window}]) by ($grouping)"
  collect "$name.max" "$name max" "max by ($grouping) (max_over_time(${unwrapped} [${window}]))"
done

# One line per group, in order; nothing matched is one line of zero counts.
groups=()
for key in "${!results[@]}"; do
  if [[ "$key" == count\|* ]]; then groups+=("${key#count|}"); fi
done
[ "${#groups[@]}" -gt 0 ] || groups=("")
while IFS= read -r group; do
  line="${group:+$group }count=${results[count|$group]:-0}"
  for name in "${number_fields[@]}"; do
    line+=" $name.count=${results[$name.count|$group]:-0} $name.sum=${results[$name.sum|$group]:-0}"
    line+=" $name.median=${results[$name.median|$group]:--} $name.p95=${results[$name.p95|$group]:--} $name.max=${results[$name.max|$group]:--}"
  done
  echo "$line"
done < <(printf '%s\n' "${groups[@]}" | sort)
