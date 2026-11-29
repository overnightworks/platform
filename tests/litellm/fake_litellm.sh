# shellcheck shell=bash
# shellcheck disable=SC2154 # work_directory, fail and the cell's own variables belong to the sourcing cell.
# Sourced by the cells that drive scripts/litellm_keys.sh through `mise run` against a fake kubectl, kcadm and curl: the
# caller sets work_directory and sources tests/failure.sh. The fakes keep the same wire format as request() in
# scripts/litellm_keys.sh, so a change to how it passes the body or the key changes them here alone.

# install_fake_litellm <bin directory>: writes the fake kubectl and curl there and puts the directory first on PATH.
#
# The fake kubectl answers the master key Secret, the Service ports and the port-forwards, and records each call in
# FAKE_STATE/calls. What else a cell reads from the cluster or from Keycloak's kcadm is answered by the file named
# FAKE_ANSWERS, which defines `answer <kubectl argument>...` that prints its answer, ends the call itself to fail it, or
# returns 1 for a call it does not know; it finds the kcadm arguments as kcadm_arguments (empty for any other call).
#
# The fake LiteLLM keeps the budgets (a JSON list) in FAKE_STATE/budgets.json and each customer row in
# FAKE_STATE/customers/<end user id>.json, and records each write as its path and body in FAKE_STATE/writes.
#   - A POST /budget/update that sets budget_reset_at arms LiteLLM's reset job: from the FAKE_JOB_TICKS-th read of a
#     customer row after it, the job sets the spend of the rows on that budget to FAKE_SPEND_AFTER_JOB (default 0) and moves
#     the budget's reset to FAKE_NEXT_RESET; FAKE_JOB_TICKS=never leaves it unrun. The reads that count are those of a
#     customer row, or, with FAKE_JOB_ON=budget, those of the budget list, so that the job runs after the
#     previous customer read and before the budget list's reply, which already shows the moved reset.
#   - A write whose path is FAKE_FAILING_WRITE is answered with 500 and FAKE_REPLY_BODY, or, with FAKE_TRANSPORT_FAILURE,
#     applied and answered by a lost connection; a write whose path is FAKE_SLOW_WRITE waits for the file
#     FAKE_STATE/release before it is applied.
#   - FAKE_READBACK_FAILS names the read (budget or customer) that fails once its own write was sent;
#     FAKE_PREWRITE_FAILS=customer fails the customer read of a run that wrote nothing yet.
# Any other path is answered by the file FAKE_ROUTES, which defines `route <path>` that sets reply and status or returns
# 1, and may call read_write_body for the body of a write.
install_fake_litellm() {
  local fake_bin="$1"
  cat >"$fake_bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
arguments=("$@")
echo "kubectl" >>"$FAKE_STATE/calls"
case " ${arguments[*]} " in
  *" sk-"*) echo "fake kubectl: a key in the arguments" >&2; exit 1 ;;
  *" rm -f -- "*) touch "$FAKE_STATE/config-removed"; exit 0 ;;
  *" bash -c "*"config credentials"*) exit 0 ;;
  *"get secret litellm "*) printf '%s' "$FAKE_MASTER_KEY" | base64 --wrap=0; exit 0 ;;
  *"get service litellm "*) printf 4000; exit 0 ;;
  *"port-forward service/litellm "*) echo "Forwarding from 127.0.0.1:4000 -> 4000"; exec "${FAKE_REAL_SLEEP:-sleep}" 600 ;;
  *"port-forward service/keycloak "*) echo "Forwarding from 127.0.0.1:8080 -> 8080"; exec "${FAKE_REAL_SLEEP:-sleep}" 600 ;;
esac
kcadm_arguments=""
for index in "${!arguments[@]}"; do
  if [ "${arguments[$index]}" = /opt/keycloak/bin/kcadm.sh ]; then
    kcadm_arguments="${arguments[*]:$((index + 1)):$((${#arguments[@]} - index - 3))}"
    break
  fi
done
# shellcheck source=/dev/null
source "$FAKE_ANSWERS"
answer "$@" || { echo "fake kubectl: unexpected $*" >&2; exit 1; }
FAKE
  cat >"$fake_bin/curl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
url="${*: -1}"
path="${url#http://127.0.0.1:}"
port="${path%%/*}"
path="/${path#*/}"
config="$(cat)"
echo "curl $path" >>"$FAKE_STATE/calls"
for argument in "$@"; do
  case "$argument" in *"$FAKE_MASTER_KEY"*) echo "fake curl: the key in the arguments" >&2; exit 1 ;; esac
done
json() { yq --input-format json --output-format json --indent 0 "$@"; }
status=200 reply='{}'
writes="$FAKE_STATE/writes"
fails_read() { [ "${FAKE_READBACK_FAILS-}" = "$1" ] && grep -q "^/$1/" "$writes"; }
# read_write_body: sets data to the JSON body, which the command passes as data = "..." in its config, and records the write.
read_write_body() {
  data="$(grep '^data = ' <<<"$config")"
  data="${data#data = \"}"
  data="$(sed 's/\\"/"/g; s/\\\\/\\/g' <<<"${data%\"}")"
  echo "$path $data" >>"$writes"
}
if [ "$port" = 8080 ]; then
  printf '{"issuer":"%s"}\n' "$FAKE_ISSUER"
  exit 0
fi
case "$config" in *"Bearer $FAKE_MASTER_KEY"*) ;; *) echo "fake curl: no master key on stdin" >&2; exit 1 ;; esac
budgets="$FAKE_STATE/budgets.json"
# run_reset_job: the job zeroes the rows on the armed budget and moves the budget's reset once enough reads have passed.
run_reset_job() {
  echo read >>"$FAKE_STATE/armed"
  [ "$(wc -l <"$FAKE_STATE/armed")" -gt "$FAKE_JOB_TICKS" ] || return 0
  local armed_budget customer
  armed_budget="$(head -n 1 "$FAKE_STATE/armed")"
  for customer in "$FAKE_STATE"/customers/*.json; do
    [ "$(yq --input-format json '.budget_id' "$customer")" != "$armed_budget" ] || json -i ".spend = ${FAKE_SPEND_AFTER_JOB:-0}" "$customer"
  done
  json -i "(.[] | select(.budget_id == \"$armed_budget\") | .budget_reset_at) = \"$FAKE_NEXT_RESET\"" "$budgets"
  rm "$FAKE_STATE/armed"
}
case "$path" in
  /budget/list)
    [ ! -f "$FAKE_STATE/armed" ] || [ "$FAKE_JOB_TICKS" = never ] || [ "${FAKE_JOB_ON-customer}" != budget ] || run_reset_job
    reply="$(cat "$budgets")"
    ! fails_read budget || status=500 ;;
  "/customer/info?end_user_id="*)
    row="$FAKE_STATE/customers/${path#*end_user_id=}.json"
    if [ ! -f "$row" ]; then status=404 reply=''; else
      [ ! -f "$FAKE_STATE/armed" ] || [ "$FAKE_JOB_TICKS" = never ] || [ "${FAKE_JOB_ON-customer}" != customer ] || run_reset_job
      reply="$(cat "$row")"
    fi
    ! fails_read customer || status=500
    [ "${FAKE_PREWRITE_FAILS-}" != customer ] || [ -s "$writes" ] || status=500 ;;
  /budget/new | /budget/update | /customer/new | /customer/update)
    read_write_body
    failing=false
    [ "${FAKE_FAILING_WRITE-}" != "$path" ] || failing=true
    [ "${FAKE_SLOW_WRITE-}" != "$path" ] || until [ -f "$FAKE_STATE/release" ]; do sleep 0.1; done
    if [ "$failing" = false ] || [ -n "${FAKE_TRANSPORT_FAILURE-}" ]; then
      id="$(yq --input-format json '.user_id // .budget_id' <<<"$data")"
      case "$path" in
        /budget/new) json -i ". + [$data]" "$budgets" ;;
        /budget/update)
          json -i "(.[] | select(.budget_id == \"$id\")) += $data" "$budgets"
          ! grep -q budget_reset_at <<<"$data" || echo "$id" >"$FAKE_STATE/armed" ;;
        /customer/new) echo '{"spend":0,"alias":null}' | json ". + $data" >"$FAKE_STATE/customers/$id.json" ;;
        /customer/update) json -i ". + $data" "$FAKE_STATE/customers/$id.json" ;;
      esac
    fi
    [ "$failing" = false ] || { [ -z "${FAKE_TRANSPORT_FAILURE-}" ] || exit 28; status=500 reply="${FAKE_REPLY_BODY-}"; } ;;
  *)
    # shellcheck source=/dev/null
    source "$FAKE_ROUTES"
    route "$path" || { echo "fake curl: unexpected $path" >&2; exit 1; } ;;
esac
case " $* " in *" --output /dev/null "*) reply="" ;; esac
printf '%s\n%s' "$reply" "$status"
FAKE
  chmod +x "$fake_bin/kubectl" "$fake_bin/curl"
  # mise puts its own kubectl before PATH and the tasks fall back to the PC's kubeconfig, so neither may be reachable.
  export PATH="$fake_bin:$PATH" MISE_DISABLE_TOOLS=kubectl,flux,flux2 KUBECONFIG=/nonexistent
  [ "$(command -v kubectl)" = "$fake_bin/kubectl" ] || fail "kubectl on PATH is not the fake"
  [ "$(command -v curl)" = "$fake_bin/curl" ] || fail "curl on PATH is not the fake"
}

# fresh_fake_state <case name>: a new FAKE_STATE with no budget, no customer row, no call and no write.
fresh_fake_state() {
  export FAKE_STATE="$work_directory/state-$1"
  rm -rf "$FAKE_STATE"
  mkdir -p "$FAKE_STATE/customers"
  : >"$FAKE_STATE/calls"
  : >"$FAKE_STATE/writes"
  echo '[]' >"$FAKE_STATE/budgets.json"
}
# put_budget <id> <max budget> <period>: a budget as an earlier run or a hand left it.
put_budget() {
  yq -i --input-format json --output-format json --indent 0 ". + [{\"budget_id\":\"$1\",\"max_budget\":$2,\"budget_duration\":\"$3\"}]" "$FAKE_STATE/budgets.json"
}
# field <JSON file> <yq expression>: a value of a row the fake keeps.
field() { yq --input-format json "$2" "$1"; }
budget_field() { field "$FAKE_STATE/budgets.json" ".[] | select(.budget_id == \"$1\") | $2"; }
