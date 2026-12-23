#!/usr/bin/env bash
# Drive `mise run secrets:new-key` (scripts/secrets_new_key.sh) on throwaway key files, with the clipboard's stand-in and
# the operator as the cell: it saves what lies on the clipboard at the Enter prompt, copies it from there to the clipboard
# again, as out of a password manager, and pastes it at the hidden prompt.
# A hybrid key enters the key file only after that proof, beside the keys the file holds, and every other end leaves the
# file as it was and the clipboard empty. No private key reaches the output, an argument, an environment or another file.
# Usage: mise exec -- tests/secrets/new_key_writes_only_after_the_copy_is_proven.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=../litellm/desktop_stand_ins.sh
source "$repository_root/tests/litellm/desktop_stand_ins.sh"
# shellcheck source=../litellm/own_session.sh
source "$repository_root/tests/litellm/own_session.sh"
umask 077
work_directory="$(mktemp -d)"
fake_bin="$work_directory/bin"
mkdir "$fake_bin"
task_pid="" input=""
# stop_all: ends the run a failed case leaves, with its session, then the directory.
stop_all() {
  [ -z "$task_pid" ] || kill -KILL -- "-$task_pid" 2>/dev/null || true
  rm -rf "$work_directory"
}
trap stop_all EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

write_desktop_stand_ins "$fake_bin"
# Each program the task runs beside the keys records its arguments and environment and runs the real one. With
# STAND_IN_COPY_HANGS timeout cuts the limit of the copy short and keeps its -k and what stands before it, so the cases do
# not wait it out.
for program in timeout mv mktemp cat tail stat; do
  printf '%s\n' '#!/usr/bin/env bash' \
    "echo \"$program \$*\" >>\"\$STAND_INS/arguments\"" \
    '/usr/bin/env >>"$STAND_INS/environments"' \
    "if [ $program = timeout ] && [ \"\${*: -1}\" = wl-copy ] && [ -n \"\${STAND_IN_COPY_HANGS-}\" ]; then set -- \"\${@:1:\$#-4}\" -k 2 2 wl-copy; fi" \
    "exec $(command -v "$program") \"\$@\"" >"$fake_bin/$program"
  chmod +x "$fake_bin/$program"
done

enter_prompt='press Enter.'
paste_prompt='(it is not shown) and press Enter:'
asked_again='is not the new key'
worthless='is worthless'

# recipients <key file>: the public halves of its keys, one per line.
recipients() { age-keygen -y "$1"; }

# prepare <case> <key file: missing|classic|hybrid|both>: a fresh directory with the key file; sets case_directory,
# key_file, before (a copy of the key file as the run starts, or none), old_key and task_command, the run of the task.
case_directory="" key_file="" before="" old_key="" task_command=()
prepare() {
  case_directory="$work_directory/$1"
  mkdir -p "$case_directory/age" "$case_directory/tmp" "$case_directory/stand-ins"
  key_file="$case_directory/age/keys.txt"
  old_key=""
  case "$2" in
    classic) age-keygen -o "$key_file" 2>/dev/null ;;
    hybrid) age-keygen -pq -o "$key_file" 2>/dev/null ;;
    both)
      age-keygen -o "$key_file" 2>/dev/null
      age-keygen -pq 2>/dev/null >>"$key_file" ;;
  esac
  before="$case_directory/before"
  if [ -e "$key_file" ]; then
    cp "$key_file" "$before"
    old_key="$(grep -m 1 '^AGE-SECRET-KEY-' "$key_file")"
  else
    before=""
  fi
  # The names the task keeps keys under, exported as a caller's shell may hold them, must not carry a key to a child.
  task_command=(env new_key_text=exported new_key=exported pasted=exported "SOPS_AGE_KEY_FILE=$key_file"
    "STAND_INS=$case_directory/stand-ins" "TMPDIR=$case_directory/tmp" "PATH=$fake_bin:$PATH"
    mise --cd "$repository_root" run secrets:new-key)
}
# start: runs the task in a session of its own with its input held open in input; sets task_pid.
start() {
  mkfifo "$case_directory/input"
  : >"$case_directory/output"
  exec {input}<>"$case_directory/input"
  "${in_own_session[@]}" "${task_command[@]}" <"$case_directory/input" >"$case_directory/output" 2>&1 {input}>&- &
  task_pid=$!
}
output() { cat "$case_directory/output"; }
# await <text> [<times>]: waits until the output holds the text that many times.
await() {
  local deadline=$((SECONDS + 60))
  until [ "$(grep -cF -- "$1" "$case_directory/output")" -ge "${2:-1}" ]; do
    kill -0 "$task_pid" 2>/dev/null || break
    [ "$SECONDS" -lt "$deadline" ] || break
    sleep 0.01
  done
  [ "$(grep -cF -- "$1" "$case_directory/output")" -ge "${2:-1}" ] ||
    fail "${case_directory##*/}: the task never printed '$1' ${2:-1} times: $(output)"
}
answer() { printf '%s\n' "$1" >&"$input"; }
# copy <text>: what the operator does in his password manager, which puts an entry's key on the clipboard.
copy() { printf '%s' "$1" >"$case_directory/stand-ins/clipboard"; }
paste_key() { copy "$1"; answer "$1"; }
end_input() { exec {input}>&-; input=""; }
status=0
finish() {
  wait_for_session "$task_pid" || fail "${case_directory##*/}: a process of the task outlived its end: $(output)"
  status=0
  wait "$task_pid" || status=$?
  task_pid=""
  [ -z "$input" ] || end_input
}
ended() { [ "$status" = "$1" ] || fail "${case_directory##*/}: the task ended $status, not $1: $(output)"; }
clipboard() { command cat "$case_directory/stand-ins/clipboard" 2>/dev/null || true; }
# save: what the operator puts into his password manager, the key on the clipboard at the Enter prompt; sets saved.
saved=""
save() {
  await "$enter_prompt"
  saved="$(clipboard)"
  [[ $saved == AGE-SECRET-KEY-PQ-1* ]] || fail "${case_directory##*/}: the clipboard holds no hybrid key at the Enter prompt"
}
# enter: saves, presses Enter and waits for the hidden prompt, at which the clipboard is empty.
enter() {
  save
  answer ""
  await "$paste_prompt"
  [ -z "$(clipboard)" ] || fail "${case_directory##*/}: the clipboard still holds something at the hidden prompt"
}
# kept_secret: no private key is in the output, an argument or an environment, or in a file beside the key file and its
# copy, and nothing is left beside the key file or in the temporary directory.
kept_secret() {
  local key found
  for key in "$saved" "$old_key"; do
    [ -n "$key" ] || continue
    found="$(grep -rlF -- "$key" "$case_directory" | grep -vxF -e "$key_file" -e "$case_directory/before" || true)"
    [ -z "$found" ] || fail "${case_directory##*/}: a private key is in ${found//$'\n'/, }"
  done
  ! grep -rqF -- AGE-SECRET-KEY- "$case_directory/output" || fail "${case_directory##*/}: the output holds a private key"
  [ -z "$(ls -A "$case_directory/tmp")" ] || fail "${case_directory##*/}: a temporary file stays: $(ls -A "$case_directory/tmp")"
  [ "$(ls -A "$case_directory/age" 2>/dev/null || true)" = "$([ -e "$key_file" ] && echo keys.txt || true)" ] ||
    fail "${case_directory##*/}: beside the key file lies $(ls -A "$case_directory/age")"
}
# unchanged: the key file is as the run found it and the clipboard is empty.
unchanged() {
  if [ -n "$before" ]; then
    cmp -s "$before" "$key_file" || fail "${case_directory##*/}: the key file changed"
  else
    [ ! -e "$key_file" ] || fail "${case_directory##*/}: a key file was made"
  fi
  [ -z "$(clipboard)" ] || fail "${case_directory##*/}: the clipboard is not empty"
  kept_secret
}
# written: the task ended 0 after the proof; the key file has mode 600, begins with the file as it was, holds the old
# keys and the saved one and nothing else, and the last line names the copy and each key by its start and end.
written() {
  local expected new_recipient recipient last
  finish
  ended 0
  [ "$(command stat --format=%a "$key_file")" = 600 ] || fail "${case_directory##*/}: the key file has no mode 600"
  new_recipient="$(age-keygen -y <<<"$saved")"
  expected="$new_recipient"
  if [ -n "$before" ]; then
    expected="$(recipients "$before")"$'\n'"$new_recipient"
    cmp -s -n "$(command stat --format=%s "$before")" "$before" "$key_file" ||
      fail "${case_directory##*/}: the old lines of the key file changed"
  fi
  [ "$(recipients "$key_file")" = "$expected" ] || fail "${case_directory##*/}: the key file holds other keys than expected"
  last="$(command tail -n 1 "$case_directory/output")"
  [[ $last == *"password manager holds a copy of the new key ${new_recipient:0:12}"* ]] ||
    fail "${case_directory##*/}: the last line does not say that the copy is proven: $last"
  while IFS= read -r recipient; do
    [[ $last == *"${recipient:0:12}"* && $last == *"${recipient: -6}"* ]] ||
      fail "${case_directory##*/}: the last line lacks a key of the file: $last"
  done <<<"$expected"
  ! grep -qF -- "$new_recipient" "$case_directory/output" || fail "${case_directory##*/}: the whole recipient is printed"
  [ -z "$(clipboard)" ] || fail "${case_directory##*/}: the clipboard is not empty"
  kept_secret
}

for state in missing classic; do
  prepare "created-$state" "$state"
  start
  save
  if [ "$state" = classic ]; then
    for words in "NEW entry" "Keep the old entry and rename it" "alone opens everything stored before the move"; do
      output | grep -qF -- "$words" || fail "classic: before the Enter prompt the output lacks '$words': $(output)"
    done
  else
    output | grep -qF "new entry" || fail "missing: the prompt asks for no new entry: $(output)"
  fi
  [ -z "$before" ] && [ ! -e "$key_file" ] || cmp -s "$before" "$key_file" || fail "$state: written before the proof"
  enter
  paste_key "$saved"
  written
  echo "$state key file: written after the copy was proven"
done

# A terminal shows what is typed unless the task hides it, so the key is pasted at both prompts of a run in one: at the
# first, as a hurried operator may instead of only pressing Enter, and at the hidden one. A second run has a Ctrl-Z before
# each paste, a third ends with Ctrl-C at the hidden one, a fourth with Ctrl-C at the first and again while the
# clipboard is still being emptied, and a fifth with two Ctrl-C while it is emptied after Enter. Each run leaves the
# terminal the settings it found by the time `mise run` returns.
keeps_settings='trap : INT; found="$(stty -g)"; status=0; "$@" || status=$?
[ "$(stty -g)" = "$found" ] || echo "the terminal settings changed"; exit "$status"'
for typing in paste suspend abort abort-twice abort-double; do
  prepare "typed-in-a-terminal-$typing" classic
  status=0 last_prompt="$paste_prompt" slow_clear=""
  [[ $typing != abort-?* ]] || { last_prompt='the stand-in empties the clipboard' slow_clear=yes; }
  STAND_IN_CLEAR_SLOW="$slow_clear" in_terminal "$typing" "$case_directory/stand-ins/clipboard" \
    "$case_directory/output" "$enter_prompt" "$last_prompt" -- bash -c "$keeps_settings" bash "${task_command[@]}" ||
    status=$?
  ! output | grep -qF "the terminal settings changed" || fail "${case_directory##*/}: the terminal settings changed"
  if [[ $typing == abort* ]]; then
    ended 130
    saved=""
    unchanged
    continue
  fi
  ended 0
  saved="$(grep '^AGE-SECRET-KEY-PQ-1' "$key_file")"
  [ -z "$(clipboard)" ] || fail "${case_directory##*/}: the clipboard is not empty"
  kept_secret
done
echo "a key pasted at either prompt of a terminal is not shown, also after a Ctrl-Z"

# A job of the operator's shell that does not own the terminal is stopped when it sets the terminal or reads from it, and
# `kill %1` ends it: a run started with `&` before it makes a key, and one stopped with the key on the clipboard and
# continued with bg after it, whose clean-up empties the clipboard.
end_job='[ -n "$(jobs -s)" ] || exit 9; kill %1; wait -f %1'
for job in started-in-the-background continued-in-the-background; do
  prepare "$job" classic
  if [ "$job" = started-in-the-background ]; then
    shell_runs='"$@" & wait %1' stop_at_copy=""
  else
    shell_runs='"$@"; bg %1; wait %1' stop_at_copy=yes
  fi
  status=0
  STAND_IN_STOP_AT_COPY="$stop_at_copy" in_terminal paste "$case_directory/stand-ins/started" "$case_directory/output" \
    -- bash --norc --noprofile -i -c "echo >'$case_directory/stand-ins/started'; $shell_runs; $end_job" bash \
    "${task_command[@]}" || status=$?
  ended 143
  unchanged
  if [ "$job" = started-in-the-background ]; then
    [ ! -e "$case_directory/stand-ins/copies" ] || fail "$job: the key reached the clipboard of a run without the terminal"
  else
    [ -s "$case_directory/stand-ins/copies" ] || fail "$job: the key never reached the clipboard"
  fi
done
echo "kill ends a job without the terminal and leaves the clipboard empty; one started with & never takes the key there"

prepare no-final-newline classic
printf '%s' "$(command cat "$key_file")" >"$key_file"
cp "$key_file" "$before"
start
enter
paste_key "$saved"
written
echo "a classic key file without a final newline keeps its line and gains the hybrid key"

prepare linked-directory missing
rmdir "$case_directory/age"
mkdir "$case_directory/target"
ln -s target "$case_directory/age"
start
enter
paste_key "$saved"
finish
ended 0
[ "$(command stat --format=%a "$case_directory/target/keys.txt")" = 600 ] ||
  fail "linked-directory: no key file at mode 600 in the link's target"
echo "a linked key directory is judged by its target"

for state in hybrid both; do
  # A hybrid key alone, and one beside a classic key.
  prepare "kept-$state" "$state"
  start
  finish
  ended 0
  output | grep -qF "already holds a hybrid key, nothing made" || fail "kept-$state: the task does not say so: $(output)"
  cmp -s "$before" "$key_file" || fail "kept-$state: the key file changed"
  [ ! -e "$case_directory/stand-ins/copies" ] || fail "kept-$state: the clipboard was used"
  kept_secret
  echo "$state: a key file that holds a hybrid key is kept and nothing made"
done

prepare asked-again classic
start
enter
times=0
for paste in "not-a-key" "" "$old_key" "$(age-keygen -pq 2>/dev/null | command tail -n 1)"; do
  paste_key "$paste"
  times=$((times + 1))
  await "$asked_again" "$times"
  cmp -s "$before" "$key_file" || fail "asked-again: written after a wrong paste"
done
paste_key "$saved"
written
echo "a wrong paste, an empty one, the old key and another hybrid key are asked again, and nothing is written until the new one"

prepare old-key-then-abort classic
start
enter
paste_key "$old_key"
await "$asked_again"
end_by_signal group:INT:0 "$task_pid"
finish
ended 130
unchanged
echo "an abort after the old key was pasted leaves the file and empties the clipboard"

for state in missing classic; do
  for stage in before-enter after-enter; do
    prepare "input-ends-$stage-$state" "$state"
    start
    if [ "$stage" = before-enter ]; then save; else enter; copy "$saved"; fi
    end_input
    finish
    ended 1
    unchanged
    if [ "$stage" = after-enter ]; then
      output | grep -qF "$worthless" || fail "${case_directory##*/}: the saved entry is not named worthless: $(output)"
    else
      ! output | grep -qF "$worthless" || fail "${case_directory##*/}: an entry is named worthless before Enter: $(output)"
    fi
  done
done
echo "input that ends at a prompt aborts, leaves the file and empties the clipboard; after Enter the entry is named worthless"

# A second signal soon after the first is the clean-up's owner's to withstand, which every_end_runs_the_clean_up_once.sh
# drives; here the group gets each signal twice without a gap, and HUP and TERM go once to the `mise run` process alone.
for stage in before-enter after-enter; do
  for signal_end in group:HUP:0 group:INT:0 group:TERM:0 run:HUP:0 run:TERM:0; do
    IFS=: read -r _ signal_name _ <<<"$signal_end"
    prepare "$stage-$signal_end" classic
    start
    if [ "$stage" = before-enter ]; then save; else enter; copy "$saved"; fi
    end_by_signal "$signal_end" "$task_pid"
    finish
    ended "${signal_status[$signal_name]}"
    unchanged
    # A closed or signalled run that still has its output says what to do with the entry.
    if [ "$stage" = after-enter ]; then
      output | grep -qF "$worthless" || fail "$stage-$signal_end: the saved entry is not named worthless: $(output)"
    fi
  done
  echo "HUP, INT and TERM to the group and HUP and TERM to mise run alone $stage leave the file and empty the clipboard"
done

for signal_name in HUP INT TERM; do
  prepare "during-copy-$signal_name" classic
  STAND_IN_SIGNAL_AT_COPY="$signal_name" start
  finish
  ended "${signal_status[$signal_name]}"
  [ -s "$case_directory/stand-ins/copies" ] || fail "during-copy-$signal_name: the key never reached the clipboard"
  unchanged
done
echo "a HUP, INT or TERM while wl-copy takes the key empties the clipboard"

prepare copy-hangs classic
STAND_IN_COPY_HANGS=yes start
wait_for_file "$case_directory/stand-ins/copies" "$task_pid" || fail "copy-hangs: the key never reached the clipboard: $(output)"
kill -TERM "$task_pid"
finish
ended 143
unchanged
echo "a TERM to mise run alone while the copy does not end ends the task, which empties the clipboard"

prepare copy-times-out classic
STAND_IN_COPY_HANGS=yes start
finish
ended 1
output | grep -qF "wl-copy failed or did not finish copying the key" || fail "copy-times-out: $(output)"
[ -s "$case_directory/stand-ins/copies" ] || fail "copy-times-out: the key never reached the clipboard"
unchanged
echo "a copy that runs into its limit fails the task, which empties the clipboard"

# The second Ctrl-C makes `mise run` return at once, so the first must have ended the copy for the terminal to be its own.
prepare copy-hangs-interrupted classic
status=0 saved=""
STAND_IN_COPY_HANGS=yes in_terminal interrupt-double "$case_directory/stand-ins/copies" "$case_directory/output" \
  bash -c "$keeps_settings" bash "${task_command[@]}" || status=$?
! output | grep -qF "the terminal settings changed" || fail "${case_directory##*/}: the terminal settings changed"
ended 130
unchanged
echo "two Ctrl-C at a copy that does not end end the task and leave the terminal the settings it found"

prepare clear-fails classic
STAND_IN_CLEAR_FAILS=yes start
save
answer ""
finish
ended 1
output | grep -qF "a paste would prove nothing" || fail "clear-fails: the task does not name the clear: $(output)"
output | grep -qF "may still hold a private key" || fail "clear-fails: the task does not say what the clipboard holds: $(output)"
! output | grep -qF "$paste_prompt" || fail "clear-fails: the task asked for a paste"
cmp -s "$before" "$key_file" || fail "clear-fails: the key file changed"
echo "a clipboard that cannot be cleared asks for no paste and writes nothing"

# Another run or an editor writes the key file while this one waits for the paste.
for state in missing classic; do
  prepare "changed-meanwhile-$state" "$state"
  start
  enter
  age-keygen 2>/dev/null >>"$key_file"
  cp "$key_file" "$case_directory/before"
  before="$case_directory/before"
  paste_key "$saved"
  finish
  ended 1
  output | grep -qF "would not hold exactly the expected keys" || fail "${case_directory##*/}: $(output)"
  unchanged
done
echo "a key file that changed during the prompts is not replaced"
