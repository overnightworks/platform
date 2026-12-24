# shellcheck shell=bash
# Sourced by the cells that drive one keycloak task through `mise run` against the fake kubectl of fake_kcadm.sh: the
# caller sets repository_root and task, the task's name, and hands install_task_fake its `answer` function.
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=fake_kcadm.sh
source "$repository_root/tests/keycloak/fake_kcadm.sh"
# shellcheck source=../litellm/own_session.sh
source "$repository_root/tests/litellm/own_session.sh"
work_directory="$(mktemp -d)"
run_pid=""
# A failed case may leave the last run's session behind.
trap '[ -z "$run_pid" ] || end_session "$run_pid"; rm -rf "$work_directory"' EXIT

# answer_user_search: Keycloak's answer to the user search in kcadm_arguments over the users on stdin, one
# `id|username|yes or no for a service account|email` a line: a quoted value matches a username or an email exactly,
# case-insensitively, and a service account never answers.
answer_user_search() {
  local searched id username is_service_account email found=()
  searched="$(sed -n 's/.*--query search="\([^"]*\)".*/\1/p' <<<"$kcadm_arguments")"
  searched="${searched,,}"
  if [[ "$kcadm_arguments" == *"--offset 0 "* ]]; then
    while IFS='|' read -r id username is_service_account email; do
      [ "$is_service_account" = no ] || continue
      if [ "$username" = "$searched" ] || [ "$email" = "$searched" ]; then
        found+=("{\"id\": \"$id\", \"username\": \"$username\"}")
      fi
    done
  fi
  echo "[$(IFS=,; echo "${found[*]}")]"
}

# install_task_fake: takes the function `answer` from stdin, as write_fake_kubectl says, which may call
# answer_user_search, and puts the fake kubectl first on PATH.
install_task_fake() {
  export FAKE_ANSWERS="$work_directory/answers"
  { declare -f answer_user_search; cat; } >"$FAKE_ANSWERS"
  install_fake_kcadm "$work_directory/bin"
}

# new_case <case name>: sets FAKE_STATE and output_file for one run of the task.
new_case() {
  export FAKE_STATE="$work_directory/state-$1"
  mkdir "$FAKE_STATE"
  output_file="$work_directory/output-$1"
}
show_output() { sed 's/^/  /' "$output_file" >&2; }

# run_task <case name> <task argument>...: runs the task and sets status, output_file and FAKE_STATE.
run_task() {
  local case_name="$1"
  shift
  new_case "$case_name"
  status=0
  { echo "line before the task"; (cd "$repository_root" && mise run "$task" "$@") || status=$?; } >"$output_file" 2>&1
  [ "$(head -n 1 "$output_file")" = "line before the task" ] ||
    { show_output; fail "$case_name: the task overwrote what its caller had written to the same file"; }
}

# one_line <what failed>: the task says one line only.
one_line() {
  [ "$(grep -cF "$task: " "$output_file")" = 1 ] ||
    { show_output; fail "$1 makes the task say more or less than one line"; }
}

# interrupted_run <signal> <call, as FAKE_SIGNAL_AT> <line it ends on> <task argument>...: the task, signalled during
# that call, ends with the signal's status on that one line.
interrupted_run() {
  local signal="$1" call="$2" line="$3"
  shift 3
  export FAKE_FAILS="" FAKE_SIGNAL="$signal" FAKE_SIGNAL_AT="$call"
  new_case "$signal-$call"
  status=0
  run_in_terminal "$output_file" "$task" "$@" || status=$?
  [ "$status" = "${signal_status[$signal]}" ] ||
    { show_output; fail "SIG$signal during the $call ended $status, not ${signal_status[$signal]}"; }
  grep -qF "$task: interrupted; $line" "$output_file" ||
    { show_output; fail "SIG$signal during the $call does not end on 'interrupted; $line'"; }
  one_line "SIG$signal during the $call"
}

# read_back_run <signal> <task argument>...: the task's output is a pipe filled to its capacity, so its last line stands
# still after the read back, where the signal to its process group meets it and the task says that all is read back.
read_back_run() {
  local signal="$1" pipe child deadline=$((SECONDS + 60)) full
  shift
  export FAKE_FAILS="" FAKE_SIGNAL_AT=""
  new_case "read-back-$signal"
  mkfifo "$FAKE_STATE/output-pipe"
  exec {full}<>"$FAKE_STATE/output-pipe"
  python3 -I -c '
import os, sys
pipe = os.open(sys.argv[1], os.O_WRONLY | os.O_NONBLOCK)
for block in (b"x" * 4096, b"x"):
    try:
        while True:
            os.write(pipe, block)
    except BlockingIOError:
        pass' "$FAKE_STATE/output-pipe"
  (cd "$repository_root" && exec "${in_own_session[@]}" mise run "$task" "$@") >&"$full" 2>"$output_file" &
  run_pid=$!
  until child="$(pgrep -P "$run_pid")" && grep -qs pipe_write "/proc/$child/wchan"; do
    kill -0 "$run_pid" 2>/dev/null && [ "$SECONDS" -lt "$deadline" ] ||
      { show_output; fail "SIG$signal after the read back: the task never stood at its last line"; }
    sleep 0.02
  done
  kill "-$signal" -- "-$run_pid"
  wait_for_session "$run_pid" || { show_output; fail "SIG$signal after the read back did not end the task"; }
  status=0
  wait "$run_pid" || status=$?
  run_pid=""
  exec {full}>&-
  [ "$status" = "${signal_status[$signal]}" ] ||
    { show_output; fail "SIG$signal after the read back ended $status, not ${signal_status[$signal]}"; }
  grep -qF "$task: interrupted; everything is written and read back" "$output_file" ||
    { show_output; fail "SIG$signal after the read back does not say that everything is written"; }
  one_line "SIG$signal after the read back"
}
