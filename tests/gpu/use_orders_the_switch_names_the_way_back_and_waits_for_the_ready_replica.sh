#!/usr/bin/env bash
# Drive `mise run gpu:use` against a fake kubectl that records its calls and fails the one it is told to, for the
# outcomes the cluster cannot arrange: `speech` stops songmaker's worker and waits until its pod is gone, starts the GPU
# image and waits until it is Ready, and only then stops the small image, so the Service speech never has no
# Ready pod; `songs` does it the other way round, starting the small image at two pods and waiting until both are
# Ready before the GPU image stops and the card is free; every wait for a Deployment is for the ready replicas it was
# scaled to and never for its rollout status, which a progress deadline that ran out while a pod waited for the card
# would fail; a wait that fails ends non-zero, names the
# Deployment and the way back and makes none of the later calls; `free` runs only while speech holds the card, arms the
# user timer before its first scale, runs the voice half `songs` runs and leaves the worker alone, and a repeated `free`
# stops the timer it armed; the guarded `return`, the timer's and the early one, acts only while nobody took the card
# since and the voice is not back, finishes a return that failed after it scaled the GPU voice up while the timer is
# still armed, leaves a switch to songs that stopped halfway alone, stops the armed timer once the card is back and
# leaves it armed when the return failed; `songs` stops an armed timer before its first scale and `speech` makes no
# systemd call; an unknown user is refused before any call.
# Usage: mise exec -- tests/gpu/use_orders_the_switch_names_the_way_back_and_waits_for_the_ready_replica.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
work_directory="$(mktemp -d)"
trap 'rm -rf "$work_directory"' EXIT
fake_bin="$work_directory/bin"
calls="$work_directory/calls"
mkdir "$fake_bin"

# tests/gpu/fake_cluster_tool.sh stands for kubectl, systemd-run and systemctl.
cp "$repository_root/tests/gpu/fake_cluster_tool.sh" "$work_directory/fake"
for program in kubectl systemd-run systemctl; do ln -s ../fake "$fake_bin/$program"; done
state="$work_directory/state"
mkdir "$state"

# set_replicas <worker> <GPU voice> [<small image>]: the replicas the fake cluster reports.
set_replicas() {
  echo "$1" >"$state/acestep-worker"
  echo "$2" >"$state/speech-gpu"
  echo "${3:-0}" >"$state/speech"
}

# switch_to <user>: runs the task's script and leaves its status in `status` and its lines in `output`.
switch_to() {
  : >"$calls"
  status=0
  output="$(PATH="$fake_bin:$PATH" FAKE_CALLS="$calls" FAKE_STATE="$state" MISE_DISABLE_TOOLS=kubectl KUBECONFIG=/nonexistent "$repository_root/scripts/gpu_use.sh" "$@" 2>&1)" || status=$?
}

# expect_calls <description> <call fragment>...: the recorded calls contain the fragments in this order and nothing else.
expect_calls() {
  local description="$1" index=0 recorded
  shift
  [ "$(wc -l <"$calls")" -eq "$#" ] || fail "$description: expected $# calls, got $(wc -l <"$calls"): $(tr '\n' ';' <"$calls")"
  while IFS= read -r recorded; do
    index=$((index + 1))
    [[ "$recorded" == *"${!index}"* ]] || fail "$description: call $index is '$recorded', expected one with '${!index}'"
  done <"$calls"
}

# No fake systemctl answer stands before the first arm.
set_replicas 0 1
switch_to speech
[ "$status" -eq 0 ] || fail "speech ended $status: $output"
expect_calls "speech" \
  "scale --namespace songmaker deployment/acestep-worker --replicas=0" \
  "wait --namespace songmaker --for=delete pod" \
  "scale --namespace speech deployment/speech-gpu --replicas=1" \
  "wait --namespace speech deployment/speech-gpu --for=jsonpath={.status.readyReplicas}=1" \
  "scale --namespace speech deployment/speech --replicas=0"

switch_to songs
[ "$status" -eq 0 ] || fail "songs ended $status: $output"
expect_calls "songs" \
  "systemctl --user show" \
  "scale --namespace speech deployment/speech --replicas=2" \
  "wait --namespace speech deployment/speech --for=jsonpath={.status.readyReplicas}=2" \
  "scale --namespace speech deployment/speech-gpu --replicas=0" \
  "wait --namespace speech --for=delete pod" \
  "scale --namespace songmaker deployment/acestep-worker --replicas=1" \
  "wait --namespace songmaker deployment/acestep-worker --for=jsonpath={.status.readyReplicas}=1"

# `speech` leaves the timer alone; `songs` stops an armed one before its first scale.
: >"$state/armed"
switch_to speech
if grep -q '^systemd' "$calls" || grep -q '^systemctl' "$calls"; then fail "speech made a systemd call"; fi
switch_to songs
[[ "$status" -eq 0 && ! -e "$state/armed" ]] || fail "songs ended $status or left the bound armed: $output"
stop_line="$(grep -n '^systemctl --user stop' "$calls" | cut -d: -f1)"
scale_line="$(grep -n -m1 '^kubectl scale' "$calls" | cut -d: -f1)"
[ "$stop_line" -lt "$scale_line" ] || fail "songs scaled before it stopped the bound: $(tr '\n' ';' <"$calls")"

# A user manager that cannot be reached leaves the bound's state unknown: songs refuses before any scale.
FAKE_FAILING_CALL="systemctl --user" switch_to songs
[ "$status" -ne 0 ] || fail "songs ended 0 although nobody could say whether the bound is armed: $output"
if grep -q '^kubectl scale' "$calls"; then fail "songs scaled although the bound may be armed"; fi

# A failed wait for the GPU image names it and the way back, and the small image is never stopped.
FAKE_FAILING_CALL="wait --namespace speech deployment/speech-gpu" switch_to speech
[ "$status" -ne 0 ] || fail "a failed wait for the GPU image ended 0"
[[ "$output" == *speech-gpu* && "$output" == *"gpu:use songs"* ]] ||
  fail "a failed wait for the GPU image did not name it and the way back: $output"
if grep -q 'deployment/speech --replicas=0' "$calls"; then
  fail "a failed wait for the GPU image still stopped the small image"
fi

# The wait for a pod to go leaves out the pods that ended, which a reboot leaves behind and which hold no card, and waits
# for a pod that can still hold it: speech waits in songmaker for the worker's, songs and free in speech for the GPU voice's.
for pod_case in "speech songmaker acestep-worker" "songs speech speech-gpu" "free speech speech-gpu"; do
  read -r user pod_namespace pod_name <<<"$pod_case"
  for ended_phase in Failed Succeeded; do
    set_replicas 0 1
    printf '%s\n' "$ended_phase" >"$state/pods-$pod_namespace"
    switch_to "$user"
    [ "$status" -eq 0 ] || fail "$user waited for a $ended_phase pod: $output"
  done
  for live_phase in Running Pending; do
    set_replicas 0 1
    printf '%s\n' Failed "$live_phase" >"$state/pods-$pod_namespace"
    switch_to "$user"
    [ "$status" -ne 0 ] || fail "$user ended 0 although a $live_phase pod was still there"
    [[ "$output" == *"$pod_name"* && "$output" == *"3 minutes"* ]] ||
      fail "$user's wait for a $live_phase pod named no Deployment and bound: $output"
  done
  rm -f "$state/pods-$pod_namespace"
done

# A failed wait for the worker's pod to go ends before the GPU image starts.
FAKE_FAILING_CALL="wait --namespace songmaker" switch_to speech
[ "$status" -ne 0 ] || fail "a failed wait for the worker's pod to go ended 0"
[[ "$output" == *acestep-worker* ]] || fail "a failed wait for the worker's pod to go did not name it: $output"
if grep -q 'speech-gpu' "$calls"; then
  fail "the GPU image started although the worker's pod was still there"
fi

# A failed wait for the small image ends before the GPU image stops, so the card stays with its user.
FAKE_FAILING_CALL="wait --namespace speech deployment/speech --for" switch_to songs
[ "$status" -ne 0 ] || fail "a failed wait for the small image ended 0"
if grep -q 'speech-gpu' "$calls"; then
  fail "the GPU image stopped although the small image was not Ready"
fi

# arm_name: the unit name the recorded `systemd-run` call armed.
arm_name() { sed -n 's/^systemd-run .*--unit=\([^ ]*\) .*/\1/p' "$calls"; }

# free: from speech's state it arms the bound before its first scale, then runs the voice half and leaves the worker.
set_replicas 0 1
rm -f "$state/armed"
switch_to free
[ "$status" -eq 0 ] || fail "free ended $status: $output"
expect_calls "free" \
  "kubectl get --namespace songmaker deployment/acestep-worker" \
  "kubectl get --namespace speech deployment/speech-gpu" \
  "systemctl --user show" \
  "systemd-run --user" \
  "kubectl scale --namespace speech deployment/speech --replicas=2" \
  "kubectl wait --namespace speech deployment/speech --for=jsonpath={.status.readyReplicas}=2" \
  "kubectl scale --namespace speech deployment/speech-gpu --replicas=0" \
  "kubectl wait --namespace speech --for=delete pod"
armed_call="$(grep '^systemd-run' "$calls")"
unit_name="$(arm_name)"
[ -n "$unit_name" ] || fail "free armed no named unit: $armed_call"
[[ "$armed_call" == *" --on-active="* ]] || fail "free armed no bound: $armed_call"
read -ra armed_arguments <<<"$armed_call"
[ "${armed_arguments[-1]}" = return ] || fail "the bound does not run the return: $armed_call"
[ "$(realpath "${armed_arguments[-2]}")" = "$(realpath "$repository_root/scripts/gpu_use.sh")" ] ||
  fail "the bound does not run this script by its absolute path: $armed_call"
[[ "${armed_arguments[-2]}" == /* ]] || fail "the bound's script path is not absolute: $armed_call"
[[ "$armed_call" == *"--setenv=PATH"* && "$armed_call" == *"--setenv=KUBECONFIG"* ]] ||
  fail "the bound does not pass PATH and KUBECONFIG: $armed_call"
if grep -q 'acestep-worker --replicas' "$calls"; then fail "free scaled the worker"; fi
[[ "$output" == *"the card is free"* && "$output" == *"gpu:use return"* ]] || fail "free printed no success line with the early return: $output"

# A second free stops the timer it armed, by the name it armed, before it arms again.
set_replicas 0 1
switch_to free
[ "$status" -eq 0 ] || fail "a second free ended $status: $output"
stopped_name="$(sed -n 's/^systemctl --user stop \(.*\)$/\1/p' "$calls")"
[ -n "$stopped_name" ] || fail "a second free stopped nothing: $(tr '\n' ';' <"$calls")"
[[ "$stopped_name" == "$unit_name"* ]] || fail "the second free stopped '$stopped_name', not the unit '$unit_name' it armed"
stop_line="$(grep -n '^systemctl --user stop' "$calls" | cut -d: -f1)"
arm_line="$(grep -n '^systemd-run' "$calls" | cut -d: -f1)"
[ "$stop_line" -lt "$arm_line" ] || fail "the second free armed before it stopped the old timer"

# free refuses without a scale or an arm, names what it found and the way back: worker running, GPU voice off, state unreadable.
for state_case in "1 1" "0 0" "0 2"; do
  set_replicas $state_case
  switch_to free
  [ "$status" -ne 0 ] || fail "free ended 0 from the state '$state_case'"
  [[ "$output" == *acestep-worker* && "$output" == *speech-gpu* && "$output" == *"gpu:use speech"* && "$output" == *"gpu:use songs"* && "$output" == *"gpu:use return"* ]] ||
    fail "free's refusal from '$state_case' names no state and way back: $output"
  if grep -qE 'scale|systemd-run|systemctl' "$calls"; then fail "free made a scale or systemd call from '$state_case'"; fi
done
set_replicas 0 1
rm "$state/acestep-worker"
switch_to free
[ "$status" -ne 0 ] || fail "free ended 0 with an unreadable state"
if grep -qE 'scale|systemd-run|systemctl' "$calls"; then fail "free made a scale or systemd call with an unreadable state"; fi

# An arm that fails ends before any scale call and says the bound is not armed.
set_replicas 0 1
FAKE_FAILING_CALL="systemd-run" switch_to free
[ "$status" -ne 0 ] || fail "a failed arm ended 0"
[[ "$output" == *"gpu-use-return"* || "$output" == *"timer"* ]] || fail "a failed arm did not name the timer: $output"
if grep -q 'scale' "$calls"; then fail "free scaled although the bound was not armed"; fi

# A stale timer that cannot be stopped ends before the arm and any scale.
set_replicas 0 1
: >"$state/armed"
FAKE_FAILING_CALL="systemctl --user stop" switch_to free
[ "$status" -ne 0 ] || fail "a stale timer that would not stop ended 0"
if grep -qE 'scale|systemd-run' "$calls"; then fail "free went on although the stale timer was not stopped"; fi

# A replica count that is no number is an unreadable state.
echo none >"$state/acestep-worker"
echo 1 >"$state/speech-gpu"
switch_to free
[ "$status" -ne 0 ] || fail "free ended 0 with a replica count that is no number"

# A failed wait for the small voice ends before the GPU voice scales and leaves the bound armed.
set_replicas 0 1
rm -f "$state/armed"
FAKE_FAILING_CALL="wait --namespace speech deployment/speech --for" switch_to free
[ "$status" -ne 0 ] || fail "a failed wait for the small voice ended 0 in free"
grep -q '^systemd-run' "$calls" || fail "free armed no bound before the failed wait"
if grep -q 'speech-gpu --replicas' "$calls" || grep -q 'systemctl --user stop' "$calls"; then
  fail "a failed wait scaled the GPU voice or stopped the bound"
fi
[[ "$output" == *"run it again"* && "$output" != *"gpu:use return"* ]] ||
  fail "a failed wait for the small voice, with the GPU voice still up, named no way that works: $output"

# A failed wait for the GPU voice's pod to go in free names a way back that works while the voice stands at 0.
set_replicas 0 1
rm -f "$state/armed"
FAKE_FAILING_CALL="wait --namespace speech --for=delete" switch_to free
[ "$status" -ne 0 ] || fail "a failed wait for the GPU voice's pod ended 0 in free"
[[ "$output" == *"gpu:use return"* && "$output" != *"run it again"* ]] ||
  fail "a failed wait for the GPU voice's pod named a way back that free refuses: $output"

# return with an unreadable state fails and does not say it returned nothing because the card is not free.
set_replicas 0 0
rm "$state/acestep-worker"
switch_to return
[ "$status" -ne 0 ] || fail "return ended 0 with an unreadable state"
[[ "$output" != *"nothing returned"* ]] || fail "return said the card is not free for an unreadable state: $output"
if grep -qE 'scale|systemd-run|systemctl' "$calls"; then fail "return acted on an unreadable state"; fi

# A return that failed after it scaled the GPU voice up is finished by the next one, which then ends the bound.
for failing_call in "wait --namespace speech deployment/speech-gpu" "scale --namespace speech deployment/speech --replicas=0"; do
  set_replicas 0 0 2
  : >"$state/armed"
  FAKE_FAILING_CALL="$failing_call" switch_to return
  [[ "$status" -ne 0 && -e "$state/armed" ]] || fail "a return that failed at '$failing_call' ended $status or stopped the bound"
  # What that return left: the GPU voice scaled up, the small image still at its two pods.
  set_replicas 0 1 2
  switch_to return
  [ "$status" -eq 0 ] || fail "the return after one that failed at '$failing_call' ended $status: $output"
  grep -q 'scale --namespace speech deployment/speech --replicas=0' "$calls" ||
    fail "the return after one that failed at '$failing_call' did not finish it: $output"
  [ ! -e "$state/armed" ] || fail "the return that finished left the bound armed"
done

# A switch to songs that stopped halfway leaves the counts of an unfinished return. It stopped the timer first, here one
# that a `speech` inside a window left armed, so return leaves the switch alone.
for failing_call in "wait --namespace speech deployment/speech --for" "scale --namespace speech deployment/speech-gpu"; do
  set_replicas 0 1 0
  : >"$state/armed"
  FAKE_FAILING_CALL="$failing_call" switch_to songs
  [ "$status" -ne 0 ] || fail "a songs that failed at '$failing_call' ended 0"
  # What that songs left: the GPU voice still up, the small image scaled to its two pods.
  set_replicas 0 1 2
  switch_to return
  [ "$status" -eq 0 ] || fail "return after a songs that failed at '$failing_call' ended $status: $output"
  if grep -qE 'scale|systemd-run|systemctl --user stop' "$calls"; then
    fail "return acted after a songs that failed at '$failing_call': $(tr '\n' ';' <"$calls")"
  fi
  [[ "$output" == *"nothing returned"* ]] ||
    fail "return after a songs that failed at '$failing_call' did not say it returned nothing: $output"
done

# At those counts a user manager that cannot be reached leaves it unknown whose switch stopped: return scales nothing.
set_replicas 0 1 2
FAKE_FAILING_CALL="systemctl --user" switch_to return
[ "$status" -ne 0 ] || fail "return ended 0 although nobody could say whose switch stopped halfway: $output"
if grep -q '^kubectl scale' "$calls"; then fail "return scaled although nobody could say whose switch stopped halfway"; fi

# return acts only while nobody took the card and the voice is not back: it makes no scale call and ends 0 when the worker
# runs, when the GPU voice is back, when a GPU release raised one small pod beside it, and when no timer marks a return
# halfway, as at boot or after the timer's own run failed.
rm -f "$state/armed"
for state_case in "1 0 2" "0 1 0" "0 1 1" "1 1 0" "0 1 2"; do
  read -r worker gpu small <<<"$state_case"
  set_replicas "$worker" "$gpu" "$small"
  switch_to return
  [ "$status" -eq 0 ] || fail "return ended $status from '$state_case': $output"
  if grep -qE 'scale|systemd-run|systemctl --user stop' "$calls"; then fail "return acted from '$state_case'"; fi
  [[ "$output" == *"nothing returned"* && "$output" == *"acestep-worker stands at $worker, speech-gpu at $gpu and speech at $small"* ]] ||
    fail "return from '$state_case' did not say it returned nothing and what it found: $output"
done
# A return that fails leaves the bound armed, so the timer still gives the card back.
set_replicas 0 0
: >"$state/armed"
FAKE_FAILING_CALL="scale --namespace speech deployment/speech-gpu" switch_to return
[ "$status" -ne 0 ] || fail "a failed return ended 0"
if grep -q '^systemctl --user stop' "$calls"; then fail "a failed return stopped the bound"; fi

# A timer that cannot be stopped after the return ends non-zero and names it.
set_replicas 0 0
FAKE_FAILING_CALL="systemctl --user stop" switch_to return
[ "$status" -ne 0 ] || fail "return ended 0 although the timer was not stopped"
[[ "$output" == *"systemctl --user stop gpu-use-return.timer"* && "$output" != *"run it again"* ]] ||
  fail "a return that left the timer armed named no way that stops it: $output"

# A user manager that cannot be reached leaves the bound's state unknown: return ends non-zero and names how to stop it.
set_replicas 0 0
: >"$state/armed"
FAKE_FAILING_CALL="systemctl --user" switch_to return
[ "$status" -ne 0 ] || fail "return ended 0 although nobody could say whether the bound is armed: $output"
[[ "$output" == *"systemctl --user stop gpu-use-return.timer"* ]] ||
  fail "a return that could not ask about the bound named no way that stops it: $output"

# Without an armed timer, as at boot, return stops nothing.
set_replicas 0 0
rm "$state/armed"
switch_to return
[ "$status" -eq 0 ] || fail "return without a timer ended $status: $output"
if grep -q '^systemctl --user stop' "$calls"; then fail "return stopped a timer that was not armed"; fi

# The early return: after free, it gives the card back to speech and then ends the armed timer.
set_replicas 0 1
switch_to free
[ "$status" -eq 0 ] || fail "free before the early return ended $status: $output"
set_replicas 0 0
switch_to return
[ "$status" -eq 0 ] || fail "return ended $status with both at 0: $output"
expect_calls "return" \
  "kubectl get --namespace songmaker deployment/acestep-worker" \
  "kubectl get --namespace speech deployment/speech-gpu" \
  "kubectl get --namespace speech deployment/speech --output" \
  "kubectl scale --namespace songmaker deployment/acestep-worker --replicas=0" \
  "kubectl wait --namespace songmaker --for=delete pod" \
  "kubectl scale --namespace speech deployment/speech-gpu --replicas=1" \
  "kubectl wait --namespace speech deployment/speech-gpu --for=jsonpath={.status.readyReplicas}=1" \
  "kubectl scale --namespace speech deployment/speech --replicas=0" \
  "systemctl --user show --property=ActiveState --value $unit_name.timer" \
  "systemctl --user stop $unit_name.timer"

# An unknown user is refused before any call.
switch_to everyone
[ "$status" -ne 0 ] || fail "an unknown user ended 0"
[[ "$output" == *"unknown user 'everyone'"* ]] || fail "an unknown user was not named: $output"
[ ! -s "$calls" ] || fail "an unknown user made calls: $(tr '\n' ';' <"$calls")"

echo "gpu:use orders the switch, names the way back and waits for each Deployment's ready replica"
