# shellcheck shell=bash
# Sourced by the cells that drive a realm command through `mise run` against a fake kubectl, and by
# tests/litellm/fake_litellm.sh: the caller sources tests/failure.sh, sets work_directory and exports FAKE_ANSWERS and,
# per run, FAKE_STATE.

# interrupt_run <signal>: sends it to the mise run alone, as a supervisor that knows only its child does, and returns
# once it reached the task. The task, mise's child, sleeps in its wait for this call, so only a signal wakes it and adds
# to its switches; a task the signal does not reach goes on after five seconds.
interrupt_run() {
  local run task asleep
  run="$(cat "$FAKE_STATE/run")"
  task="$(pgrep -P "$run")"
  switches() { awk '$1 == "voluntary_ctxt_switches:" { print $2 }' "/proc/$task/status" 2>/dev/null; }
  until grep -q '^State:.S' "/proc/$task/status"; do sleep 0.01; done
  asleep="$(switches)"
  kill -"$1" "$run"
  for _ in $(seq 500); do
    [ "$(switches)" = "$asleep" ] || return 0
    sleep 0.01
  done
}

# write_fake_kubectl <path>: writes an executable fake kubectl there, made of the caller's own lines from stdin and then
# the end every fake shares, which follows how kcadm() in scripts/keycloak_kcadm.sh calls kcadm. That end answers
# kcadm's sign-in and the removal of its file itself (FAKE_STATE/signed-in and config-removed; the removal first calls
# at_removal where the answers file defines it), refuses a kcadm call without the sign-in file, and takes every other
# call to the file FAKE_ANSWERS, which defines `answer <kubectl argument>...`: it prints its answer, ends the call
# itself to fail it, or returns 1 for a call it does not know; it finds the kcadm arguments as kcadm_arguments (empty for
# any other call). The caller's lines see the kubectl arguments as arguments. An answer can call interrupt_run <signal>
# in a run of run_in_terminal.
write_fake_kubectl() {
  {
    cat <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
arguments=("$@")
FAKE
    cat
    declare -f interrupt_run
    cat <<'FAKE'
case " ${arguments[*]} " in
  *" bash -c "*"config credentials"*) touch "$FAKE_STATE/signed-in"; exit 0 ;;
esac
kcadm_arguments=""
for index in "${!arguments[@]}"; do
  if [ "${arguments[$index]}" = /opt/keycloak/bin/kcadm.sh ]; then
    [ "${arguments[-2]}" = --config ] || { echo "fake kubectl: a call without the sign-in file" >&2; exit 1; }
    kcadm_arguments="${arguments[*]:$((index + 1)):$((${#arguments[@]} - index - 3))}"
    break
  fi
done
# shellcheck source=/dev/null
source "$FAKE_ANSWERS"
case " ${arguments[*]} " in
  *" rm -f -- "*)
    ! declare -F at_removal >/dev/null || at_removal
    touch "$FAKE_STATE/config-removed"
    exit 0 ;;
esac
answer "$@" || { echo "fake kubectl: unexpected $*" >&2; exit 1; }
FAKE
  } >"$1"
  chmod +x "$1"
}

# run_in_terminal <output file> <mise run argument>...: runs the task of the repository at repository_root with a
# terminal as its input, as in an operator's shell, where mise passes a signal to its own child alone; FAKE_STATE/run
# holds mise's pid for interrupt_run. The pipe ends only with the last process that holds it, so a task that outlives its
# mise run has finished too. Returns mise's status.
run_in_terminal() {
  local command
  printf -v command '%q ' bash -c 'set -o pipefail; cd "$1"; output_file="$2"; shift 2
    (echo "$BASHPID" >"$FAKE_STATE/run" && exec mise run "$@") 2>&1 | cat >"$output_file"' run "$repository_root" "$@"
  SHELL=/bin/bash script --quiet --return --command "$command" /dev/null </dev/null
}

# install_fake_kcadm <bin directory>: writes there a fake kubectl that answers kcadm alone and refuses a secret in any
# argument, and puts the directory first on PATH.
install_fake_kcadm() {
  local fake_bin="$1"
  mkdir "$fake_bin"
  write_fake_kubectl "$fake_bin/kubectl" <<'FAKE'
for argument in "${arguments[@]}"; do
  [ "$argument" != --secret ] || { echo "fake kubectl: a secret in the arguments" >&2; exit 1; }
done
FAKE
  # mise puts its own kubectl before PATH and a task falls back to the PC's kubeconfig, so neither may be reachable.
  export PATH="$fake_bin:$PATH" MISE_DISABLE_TOOLS=kubectl,gh KUBECONFIG=/nonexistent
  [ "$(command -v kubectl)" = "$fake_bin/kubectl" ] || fail "kubectl on PATH is not the fake"
}
