# shellcheck shell=bash
# Sourced by the cells that prove a rollout fails no request of a client that holds the route cookie. A client Pod in the
# tunnel's namespace, built from CLIENT_POD with CLIENT_IMAGE, takes one cookie per pod it starts beside and, for each,
# asks Traefik with a GET loop and a POST loop and, where the app streams, holds a stream that reopens as soon as it ends.
# It keeps a new cookie it is handed, naming it first-<n> or new, and never retries, and prints "<time> <holder> <kind> <status>" lines, the status
# transport-<curl's exit code> when no answer came, or transport-unanswered for a stream still waiting at the end.
# Before the line "ready" it asks until every cookie has had a 200 and every stream is open; at the end it prints for each
# holder whether its cookie moved off all the first ones.
# Needs TUNNEL_NAMESPACE.
# shellcheck source=../client_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../client_pod.sh"

holders_script='set -u
origin=$1 host=$2 holders=$3 get_path=$4 post_path=$5 stream_path=$6 pause=$7 cookie_name=$8

new_cookie() { sed -n "s/^[Ss]et-[Cc]ookie: $cookie_name=\([^;]*\).*/\1/p" | tr -d "\r" | head -n 1; }
record() { echo "$(date +%T) $1 $2 $3"; }
# Which of the first cookies a value is, or new, so that the log names a change without the value.
which_pod() {
  number=0
  for old in $first; do
    [ "$old" != "$1" ] || { echo "first-$number"; return; }
    number=$((number + 1))
  done
  echo new
}
keep() {
  [ -n "$3" ] || return 0
  printf %s "$3" >"/tmp/cookie.$1.$2" && mv "/tmp/cookie.$1.$2" "/tmp/cookie.$1"
  record "$1" handed "$(which_pod "$3")"
}
ask() {
  holder=$1 kind=$2 path=$3
  shift 3
  : >"/tmp/headers.$holder.$kind"
  code=$(curl --silent --output /dev/null --dump-header "/tmp/headers.$holder.$kind" --max-time 10 \
    --write-out "%{http_code}" --header "Host: $host" --header "Cookie: $cookie_name=$(cat "/tmp/cookie.$holder")" \
    "$@" "$origin$path") || code=transport-$?
  keep "$holder" "$kind" "$(new_cookie <"/tmp/headers.$holder.$kind")"
  record "$holder" "$kind" "$code"
}
repeat() { while [ ! -e /tmp/stop ]; do ask "$@"; sleep "$pause"; done; }
stream() {
  while [ ! -e /tmp/stop ]; do
    : >"/tmp/pending.$1"
    { curl --no-buffer --silent --include --header "Host: $host" \
      --header "Cookie: $cookie_name=$(cat "/tmp/cookie.$1")" "$origin$stream_path"; echo "exit $?"; } |
      while IFS= read -r line; do
        case $line in
          HTTP/*)
            rm -f "/tmp/pending.$1"
            status=${line#* }
            status=${status%% *}
            status=${status%"$(printf "\r")"}
            record "$1" stream "$status"
            [ "$status" != 200 ] || : >"/tmp/open.$1"
            ;;
          [Ss]et-[Cc]ookie:*) keep "$1" stream "$(echo "$line" | new_cookie)" ;;
          "exit 0") ;;
          "exit "*)
            rm -f "/tmp/pending.$1"
            record "$1" stream "transport-${line#exit }"
            ;;
        esac
      done
    sleep 0.1
  done
}

first=" " holder=0 tries=0
while [ "$holder" -lt "$holders" ]; do
  : >/tmp/first
  code=$(curl --silent --output /dev/null --dump-header /tmp/first --max-time 10 --write-out "%{http_code}" \
    --header "Host: $host" "$origin$get_path") || code=transport-$?
  value=$(new_cookie </tmp/first)
  if [ "$code" = 200 ] && [ -n "$value" ]; then
    case $first in
      *" $value "*) ;;
      *)
        printf %s "$value" >"/tmp/cookie.$holder"
        first="$first$value "
        holder=$((holder + 1))
        ;;
    esac
  fi
  tries=$((tries + 1))
  [ "$tries" -lt 300 ] || { echo "only $holder of $holders cookies had a 200, the last status being $code"; exit 1; }
  sleep 0.2
done

last=$((holders - 1))
if [ -n "$stream_path" ]; then
  for holder in $(seq 0 "$last"); do stream "$holder" & done
  for holder in $(seq 0 "$last"); do
    tries=0
    until [ -e "/tmp/open.$holder" ]; do
      tries=$((tries + 1))
      [ "$tries" -lt 300 ] || { echo "the stream of holder $holder never opened"; exit 1; }
      sleep 0.2
    done
  done
fi
echo ready
loops=
for holder in $(seq 0 "$last"); do
  repeat "$holder" get "$get_path" &
  loops="$loops $!"
  repeat "$holder" post "$post_path" --data "" &
  loops="$loops $!"
done
for loop in $loops; do wait "$loop"; done
for holder in $(seq 0 "$last"); do
  [ ! -e "/tmp/pending.$holder" ] || record "$holder" stream transport-unanswered
  if [ "$(which_pod "$(cat "/tmp/cookie.$holder")")" = new ]; then
    record "$holder" cookie moved
  else
    record "$holder" cookie kept
  fi
done'

holders_pods=()

# holders_start <pod> <Service namespace> <Service> <host> <holders> <GET path> <POST path> <stream path or empty>
# <seconds between requests>: the client takes the cookie name from the Service's annotation.
holders_start() {
  local cookie_name
  cookie_name="$(kubectl --namespace "$2" get service "$3" \
    -o jsonpath='{.metadata.annotations.traefik\.ingress\.kubernetes\.io/service\.sticky\.cookie\.name}')"
  holders_pods+=("$1")
  shell_pod "$TUNNEL_NAMESPACE" "$1" "$holders_script" "$(traefik_web_origin)" "${@:4}" "$cookie_name"
}

# The line stands at the log's start, and the log is read whole into a variable, since a pipe's early end would fail
# kubectl under pipefail once the loops have printed much.
holders_printed_ready() {
  local log
  log="$(kubectl --namespace "$TUNNEL_NAMESPACE" logs "$1" --limit-bytes=4096 2>/dev/null)" && grep -qx ready <<<"$log"
}

# holders_ready <pod>: the Pod's cookies have had their first 200 and its streams are open.
holders_ready() {
  (until_true 180 "the client Pod $1 had its cookies and streams ready" holders_printed_ready "$1") || {
    kubectl --namespace "$TUNNEL_NAMESPACE" logs "$1" --limit-bytes=4096
    exit 1
  }
}

# holders_stop <pod>: ends the Pod's loops, sets holders_lines to its lines after "ready" and prints how often each
# holder's kind of request got each status.
holders_stop() {
  kubectl --namespace "$TUNNEL_NAMESPACE" exec "$1" -- touch /tmp/stop
  kubectl --namespace "$TUNNEL_NAMESPACE" wait "pod/$1" --timeout=2m \
    --for=jsonpath='{.status.containerStatuses[0].state.terminated.exitCode}'=0
  local log
  log="$(kubectl --namespace "$TUNNEL_NAMESPACE" logs "$1")"
  holders_lines="$(awk 'ready; /^ready$/ { ready = 1 }' <<<"$log")"
  echo "the client Pod $1, after ready, by holder, kind and status:"
  awk '{ count[$2 " " $3 " " $4]++ } END { for (seen in count) print "  " seen ": " count[seen] }' <<<"$holders_lines" | sort
}

# failed_requests <GET statuses> <POST statuses>: the lines of holders_lines whose request got none of the statuses
# expected of its kind, alternatives of a regular expression and 200 alone for a stream; transport-* is never expected.
failed_requests() {
  awk -v get_statuses="^($1)\$" -v post_statuses="^($2)\$" '($3 == "get" && $4 !~ get_statuses) ||
    ($3 == "post" && $4 !~ post_statuses) || ($3 == "stream" && $4 != 200)' <<<"$holders_lines"
}

# holders_fail_no_request <pod> <holders> <GET statuses> <POST statuses>: after holders_stop, no request failed, both
# loops of every holder asked, and every holder's cookie moved to a new pod.
holders_fail_no_request() {
  local holder kind failed
  failed="$(failed_requests "$3" "$4")"
  [ -z "$failed" ] || fail "the client Pod $1 had $(wc -l <<<"$failed") failed requests, the first: $(head -n 3 <<<"$failed" | tr '\n' ';')"
  for holder in $(seq 0 $(($2 - 1))); do
    for kind in get post; do
      grep -q " $holder $kind " <<<"$holders_lines" || fail "holder $holder of $1 sent no $kind request"
    done
    grep -q " $holder cookie moved$" <<<"$holders_lines" ||
      fail "holder $holder of $1 did not end on a new pod, being handed: $(grep " $holder handed " <<<"$holders_lines" | tail -n 5 | tr '\n' ';')"
  done
  echo "no request of the client Pod $1 failed, and each of its $2 cookies ended on a new pod"
}

# delete_holders: deletes the client Pods of holders_start, for a cell's exit trap.
delete_holders() {
  local pod
  for pod in "${holders_pods[@]}"; do
    delete_object --namespace "$TUNNEL_NAMESPACE" delete pod "$pod" --ignore-not-found --wait --timeout=2m
  done
}

# old_pods <namespace> <label selector>: sets old_pod_names to the pods there now.
old_pods() {
  local names
  names="$(kubectl --namespace "$1" get pods --selector "$2" -o name)"
  mapfile -t old_pod_names < <(printf %s "$names")
}

# await_old_pods_gone <namespace>: the pods of old_pods are gone, and the clients have had time to reach the new ones.
await_old_pods_gone() {
  kubectl --namespace "$1" wait "${old_pod_names[@]}" --for=delete --timeout=3m
  sleep 5
}

# rollout_fails_no_request <namespace> <app> <host> <GET path> <POST path> <GET statuses> <POST statuses>: a rollout
# restart of the Deployment and Service <app>, whose pods carry app.kubernetes.io/name=<app>, keeps every replica
# available and fails no request of a client that holds the route cookie, sent without a pause between them.
rollout_fails_no_request() {
  local replicas client="$1-holders"
  replicas="$(kubectl --namespace "$1" get deployment "$2" -o jsonpath='{.spec.replicas}')"
  holders_start "$client" "$1" "$2" "$3" "$replicas" "$4" "$5" "" 0
  holders_ready "$client"
  old_pods "$1" "app.kubernetes.io/name=$2"
  "$(dirname "${BASH_SOURCE[0]}")/../rollout_keeps_every_replica.sh" "$1" "$2"
  await_old_pods_gone "$1"
  holders_stop "$client"
  holders_fail_no_request "$client" "$replicas" "$6" "$7"
}
