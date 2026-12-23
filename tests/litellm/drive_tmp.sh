#!/usr/bin/env bash
# Drive scripts/clean_up.sh through `mise run` of a throwaway project, one task started by an `exec` line and one inline
# body, whose clean-up prints first, then has a failing step, then removes what the task made: the task ends by HUP, INT
# and TERM to its process group twice and to `mise run` alone, during a command substitution and in a call whose stderr
# is redirected, by a signal as it ends by itself, by a closed terminal, a typed Ctrl-C and a reader of its output that is
# gone, by itself, by a failing command and by an exit inside a function. Each time every step of the clean-up runs exactly
# once with the status the task ends with, and its message reaches the task's stderr where one is left to read it. A copy
# of the owner that does not ignore PIPE, and one that keeps errexit on, each lose the clean-up.
# Usage: mise exec -- tests/litellm/every_end_runs_the_clean_up_once.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=own_session.sh
source "$repository_root/tests/litellm/own_session.sh"
# shellcheck source=../keycloak/fake_kcadm.sh
source "$repository_root/tests/keycloak/fake_kcadm.sh"
work_directory="$(mktemp -d)"
run_pid="" reader_pid=""
# stop_all: ends what a failed case leaves: the last run's session and the reader of its output, then the directory.
stop_all() {
  [ -z "$run_pid" ] || kill -KILL -- "-$run_pid" 2>/dev/null || true
  [ -z "$reader_pid" ] || kill "$reader_pid" 2>/dev/null || true
  rm -rf "$work_directory"
}
trap stop_all EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

owner="$repository_root/scripts/clean_up.sh"
project="$work_directory/project"
mkdir "$project"
export MISE_TRUSTED_CONFIG_PATHS="$project"
cat >"$project/mise.toml" <<'PROJECT'
[tasks.line]
quiet = true
run = "exec ./task.sh"

[tasks.body]
quiet = true
run = '''
#!/usr/bin/env bash
source ./task.sh
'''
PROJECT
cat >"$project/task.sh" <<'TASK'
#!/usr/bin/env bash
# The task under test: it registers the clean-up, makes a file and ends as END says. It reads the gate, a pipe the cell
# writes to, so that it stands still until the cell acts.
set -euo pipefail
# shellcheck source=/dev/null
source "$OWNER"
clean_up() {
  echo "cleaning up after status $1" >&2
  echo "printed $1 ${2:-none}" >>"$RUN/steps"
  false
  echo failed >>"$RUN/steps"
  rm "$RUN/made"
  echo removed >>"$RUN/steps"
}
clean_up_at_end clean_up
: >"$RUN/made"
exec 3<"$RUN/gate"
ready() { echo ready >"$RUN/ready"; }
call() { ready; head -n 1 <&3; }
case "$END" in
  wait) ready; read -r -u 3 ;;
  substitution) reply="$(call)"; read -r -u 3 ;;
  redirected) call >/dev/null 2>&1; read -r -u 3 ;;
  output) ready; read -r -u 3; echo "the task goes on"; read -r -u 3 ;;
  natural) ;;
  failing) false ;;
  exit) leave() { exit 7; }; leave ;;
esac
TASK
chmod +x "$project/task.sh"

# new_run: a fresh directory for one run, with its gate held open for both sides.
run="" gate=""
new_run() {
  [ -z "$gate" ] || exec {gate}>&-
  run="$(mktemp -d "$work_directory/run-XXXXXX")"
  mkfifo "$run/gate"
  exec {gate}<>"$run/gate"
}
# start <task> <END> [<owner> [<file for both outputs>]]: starts `mise run` of the throwaway task in a session of its own
# and sets run and run_pid; its stdout and stderr go to run's output and errors, or both to the file named.
start() {
  new_run
  local output="${4:-$run/output}"
  if [ -n "${4-}" ]; then
    (cd "$project" && RUN="$run" END="$2" OWNER="${3:-$owner}" exec "${in_own_session[@]}" mise run "$1") >"$output" 2>&1 &
  else
    (cd "$project" && RUN="$run" END="$2" OWNER="${3:-$owner}" exec "${in_own_session[@]}" mise run "$1") \
      >"$output" 2>"$run/errors" &
  fi
  run_pid=$!
  echo "$run_pid" >"$run/run"
}
ready() { wait_for_file "$run/ready" "$run_pid" || fail "$1: the task ended before it was ready: $(cat "$run"/errors 2>/dev/null)"; }
# finish <case>: waits for every process of the run and sets status to what mise ended with.
status=0
finish() {
  wait_for_session "$run_pid" || fail "$1: the run did not end; its steps: $(cat "$run/steps" 2>/dev/null)"
  status=0
  wait "$run_pid" || status=$?
  run_pid=""
}
# cleaned <case> <status> <signal>: each step of the clean-up ran exactly once, told the status and the signal, and what
# the task made is gone.
cleaned() {
  local steps
  steps="$(cat "$run/steps" 2>/dev/null || true)"
  [ "$steps" = "printed $2 $3"$'\nfailed\nremoved' ] ||
    fail "$1: the clean-up's steps are '${steps//$'\n'/, }', not one each after status $2 and signal $3"
  [ ! -e "$run/made" ] || fail "$1: what the task made is left"
}
told() { grep -q 'cleaning up after status ' "$run/errors" || fail "$1: the task's stderr lacks the message: $(cat "$run/errors")"; }
ended() { [ "$status" = "$2" ] || fail "$1: mise run ended $status, not $2"; }

twice_runs=${TWICE_RUNS:-200} once_runs=${ONCE_RUNS:-100}
# The temporary drive of one end. strace, detached from the run so that mise keeps its pid and leads its session, names
# who calls kill and what the task receives.
command -v strace >/dev/null || fail "strace is missing"
in_own_session+=(strace -DDD -f -qq -e trace=kill,wait4 -e signal=INT,TERM -o "$work_directory/strace")
drive() {
  local case_name="$1" index outcome status name sent task_pid mise_pid deadline term_shown=""
  declare -A counts=()
  for index in $(seq "$2"); do
    rm -f "$work_directory/strace"
    start body substitution
    ready "$case_name"
    task_pid="$(pgrep -P "$run_pid" -x bash)"
    mise_pid="$run_pid"
    if [[ "$3" == once ]]; then kill -INT -- "-$run_pid"; else end_by_signal "$3" "$run_pid"; fi
    if timeout 10 bash -c 'while pgrep --session "$0" >/dev/null; do sleep 0.02; done' "$run_pid"; then
      outcome=ended
    else
      outcome="still running 10 s after the signal"
      kill -KILL -- "-$run_pid" 2>/dev/null || true
    fi
    status=0
    wait "$run_pid" || status=$?
    deadline=$((SECONDS + 10))
    until grep -Eq "^$run_pid +\+\+\+" "$work_directory/strace" || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.02; done
    run_pid=""
    name="$(head -n 1 "$run/steps" 2>/dev/null || echo none)"
    sent="$(awk -v task="$task_pid" '$1 != task && $2 ~ "^kill\\(" task "," { sub("\\).*", "", $3); printf "%s ", $3 }' "$work_directory/strace")"
    if [[ "$name" == *TERM* && -z "$term_shown" ]]; then
      term_shown=yes
      echo "the first run that reported TERM; mise run is $mise_pid, the task $task_pid:"
      sed 's/^/    /' "$work_directory/strace"
    fi
    outcome="$outcome, mise ended $status, clean-up '$name', kill calls of others at the task: ${sent:-none}"
    counts["$outcome"]=$((${counts["$outcome"]-0} + 1))
  done
  echo "$case_name, $2 runs:"
  for outcome in "${!counts[@]}"; do echo "  ${counts[$outcome]} x $outcome"; done
}
bash --version | head -n 1
mise --version
drive "body, substitution, group:INT:0.01" "$twice_runs" group:INT:0.01
drive "body, substitution, one INT to the group" "$once_runs" once
exit 0

for task in line body; do
  for end in wait substitution redirected; do
    for signal_end in "${signal_ends[@]}"; do
      case_name="$task, $end, $signal_end"
      IFS=: read -r reach signal_name _ <<<"$signal_end"
      start "$task" "$end"
      ready "$case_name"
      if [ "$reach" = run ] && [ "$end" != wait ]; then
        # The signal waits for the call to end, which the gate lets happen once the signal reached the task.
        FAKE_STATE="$run" interrupt_run "$signal_name"
        echo go >&"$gate"
      else
        end_by_signal "$signal_end" "$run_pid"
      fi
      finish "$case_name"
      cleaned "$case_name" "${signal_status[$signal_name]}" "$signal_name"
      told "$case_name"
      ended "$case_name" "${signal_status[$signal_name]}"
    done
  done
  echo "$task: HUP, INT and TERM to the group twice and HUP and TERM to mise run alone, while the task waits, during a command substitution and in a redirected call, clean up once with the message on stderr"

  # The task goes on to its own end as the signal comes: it ends with its own status or the signal's.
  for signal_name in HUP INT TERM; do
    for gap in 0 0.001 0.002 0.004 0.008; do
      case_name="$task, $signal_name ${gap}s after the task goes on to its end"
      start "$task" wait
      ready "$case_name"
      echo go >&"$gate"
      sleep "$gap"
      kill "-$signal_name" -- "-$run_pid" 2>/dev/null || true
      finish "$case_name"
      if grep -q "^printed 0 none$" "$run/steps"; then
        cleaned "$case_name" 0 none
      else
        cleaned "$case_name" "${signal_status[$signal_name]}" "$signal_name"
      fi
    done
  done
  echo "$task: a signal as the task ends by itself cleans up once"

  for own_end in natural:0 failing:1 exit:7; do
    IFS=: read -r end expected <<<"$own_end"
    start "$task" "$end"
    finish "$task, $end"
    cleaned "$task, $end" "$expected" none
    told "$task, $end"
    ended "$task, $end" "$expected"
  done
  echo "$task: its own end, a failing command and exit 7 inside a function clean up once with status 0, 1 and 7"

  run="" case_name="$task, typed Ctrl-C"
  new_run
  status=0
  RUN="$run" END=wait OWNER="$owner" in_terminal interrupt "$run/ready" "$run/errors" mise --cd "$project" run "$task" ||
    status=$?
  cleaned "$case_name" 130 INT
  told "$case_name"
  ended "$case_name" 130
  echo "$task: a typed Ctrl-C cleans up once"
done

# closed_terminal <task> <owner>: runs the task in a terminal and closes it while it waits.
closed_terminal() {
  new_run
  status=0
  RUN="$run" END=wait OWNER="$2" in_terminal close "$run/ready" "$run/errors" mise --cd "$project" run "$1" || status=$?
}
# reader_gone <task> <owner> <wait|output>: runs the task with its output in a pipe whose reader ends while it waits, then
# ends it by a TERM, or lets it write into the pipe that nothing reads.
reader_gone() {
  local pipe="$work_directory/output-pipe"
  rm -f "$pipe"
  mkfifo "$pipe"
  cat "$pipe" >/dev/null &
  reader_pid=$!
  start "$1" "$3" "$2" "$pipe"
  wait_for_file "$run/ready" "$run_pid" || fail "reader gone, $1: the task ended before it was ready"
  kill "$reader_pid"
  wait "$reader_pid" 2>/dev/null || true
  reader_pid=""
  if [ "$3" = wait ]; then
    kill -TERM -- "-$run_pid"
  else
    echo go >&"$gate"
  fi
  finish "reader gone, $1"
}

for task in line body; do
  closed_terminal "$task" "$owner"
  cleaned "$task, closed terminal" 129 HUP
  ended "$task, closed terminal" 129
  reader_gone "$task" "$owner" wait
  cleaned "$task, reader gone and TERM" 143 TERM
  ended "$task, reader gone and TERM" 143
  reader_gone "$task" "$owner" output
  cleaned "$task, output into a pipe nothing reads" 0 none
  echo "$task: a closed terminal, a gone reader of its output with a TERM and a write nothing reads clean up once"
done

mutant "$owner" "$work_directory/without_pipe.sh" 's/^\(  trap "" HUP INT TERM\) PIPE$/\1/'
mutant "$owner" "$work_directory/without_errexit_off.sh" '/^  set +e$/d'
for task in line body; do
  reader_gone "$task" "$work_directory/without_pipe.sh" wait
  [ -e "$run/made" ] || fail "$task: without PIPE ignored a gone reader loses nothing, so this cell proves nothing"
  closed_terminal "$task" "$work_directory/without_errexit_off.sh"
  [ -e "$run/made" ] || fail "$task: with errexit on a closed terminal loses nothing, so this cell proves nothing"
done
echo "the mutant without PIPE loses the clean-up to a gone reader, and the one with errexit on to a closed terminal"
