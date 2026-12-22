#!/usr/bin/env bash
# The fake behind kubectl, systemd-run and systemctl in the cells under tests/gpu and tests/bootstrap: it records each call as
# its program, subcommand and arguments in $FAKE_CALLS, so the order across them is read, and fails the call that contains
# FAKE_FAILING_CALL. `kubectl get` answers the replicas of a Deployment from a state file of its name in $FAKE_STATE, and
# fails without one; `kubectl wait --for=delete pod` fails, as a timeout does, while a pod of the phases listed one per line in $FAKE_STATE/pods-<namespace>
# is left that the call's --field-selector `status.phase!=<phase>` terms do not exclude; `kubectl get --raw` fails as often as $FAKE_STATE/readyz-failures counts; `systemctl show` reports the timer's state as
# active once `systemd-run` armed a timer, until `systemctl stop` ended it.
call="$(basename "$0") $*"
echo "$call" >>"$FAKE_CALLS"
if [ -n "${FAKE_FAILING_CALL:-}" ] && [[ "$call" == *"$FAKE_FAILING_CALL"* ]]; then
  exit 1
fi
case "$(basename "$0") $*" in
  "kubectl get --raw "*)
    # The API server answers once the failures FAKE_STATE/readyz-failures counts are used up.
    if [ -s "$FAKE_STATE/readyz-failures" ] && [ "$(cat "$FAKE_STATE/readyz-failures")" -gt 0 ]; then
      echo $(($(cat "$FAKE_STATE/readyz-failures") - 1)) >"$FAKE_STATE/readyz-failures"
      exit 1
    fi
    ;;
  "kubectl wait "*"--for=delete pod"*)
    namespace=""
    selector=""
    previous=""
    for argument in "$@"; do
      case "$previous" in
        --namespace) namespace="$argument" ;;
        --field-selector) selector="$argument" ;;
      esac
      case "$argument" in
        --field-selector=*) selector="${argument#--field-selector=}" ;;
      esac
      previous="$argument"
    done
    [ -s "$FAKE_STATE/pods-$namespace" ] || exit 0
    while IFS= read -r phase; do
      [[ ",$selector," == *",status.phase!=$phase,"* ]] || exit 1
    done <"$FAKE_STATE/pods-$namespace"
    ;;
  "kubectl get "*)
    for argument in "$@"; do
      if [[ "$argument" == deployment/* ]]; then cat "$FAKE_STATE/${argument#deployment/}" || exit 1; fi
    done
    ;;
  "systemd-run "*) : >"$FAKE_STATE/armed" ;;
  "systemctl --user show --property=ActiveState"*)
    if [ -e "$FAKE_STATE/armed" ]; then echo active; else echo inactive; fi
    ;;
  "systemctl --user stop"*) rm -f "$FAKE_STATE/armed" ;;
esac
