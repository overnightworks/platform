#!/usr/bin/env bash
# Run the commands of mise.toml's gpu-use-return-at-boot unit, as systemd runs them (ExecStartPre, then ExecStart), against
# the fake cluster of tests/gpu: it waits until the API server answers /readyz and then, after a free window (acestep-worker
# and speech-gpu both at 0), scales the GPU voice back up; while songmaker holds the card and while speech holds it, it
# scales nothing.
# Usage: mise exec -- tests/bootstrap/boot_unit_returns_the_card_after_a_reboot_inside_a_free_window_and_changes_nothing_else.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
work_directory="$(mktemp -d)"
trap 'rm -rf "$work_directory"' EXIT
unit=.bootstrap.linux.systemd.units.gpu-use-return-at-boot
unit_value() { yq -p toml -oy "$unit.$1" "$repository_root/mise.toml"; }
exec_start_pre="$(unit_value 'exec_start_pre[0]')"
exec_start="$(unit_value exec_start)"
[ "$(unit_value type)" = oneshot ] || fail "the boot unit is not a oneshot"
[ "$(unit_value wanted_by[0])" = default.target ] || fail "the boot unit is not enabled for the user manager's default.target"
[ "$(unit_value start)" = false ] || fail "the boot unit may run at an apply, inside a window"
[ "$(unit_value working_directory)" = "~/git/platform" ] || fail "the boot unit does not run in the main checkout, where mise's shims find kubectl"
timeout="$(unit_value timeout_start_sec)"
[[ "$timeout" =~ ^[0-9]+(s|sec|min|m|h)?$ && "${timeout%%[!0-9]*}" -gt 0 ]] || fail "the boot unit's wait for the API server has no finite bound: '$timeout'"

# The unit's commands with the cell's home, where the main checkout's path leads to this repository.
test_home="$work_directory/home"
mkdir -p "$test_home/git" "$work_directory/bin" "$work_directory/state"
ln -s "$repository_root" "$test_home/git/platform"
cp "$repository_root/tests/gpu/fake_cluster_tool.sh" "$work_directory/fake"
for program in kubectl systemd-run systemctl sleep; do ln -s ../fake "$work_directory/bin/$program"; done
exec_start_pre="${exec_start_pre//%h/$test_home}"
exec_start="${exec_start/#\~/$test_home}"
calls="$work_directory/calls"
state="$work_directory/state"

# boot <worker replicas> <GPU voice replicas> <readyz failures>: runs the unit and leaves its status in `status`.
boot() {
  echo "$1" >"$state/acestep-worker"
  echo "$2" >"$state/speech-gpu"
  echo "$3" >"$state/readyz-failures"
  : >"$calls"
  status=0
  (
    export PATH="$work_directory/bin:$PATH" FAKE_CALLS="$calls" FAKE_STATE="$state" HOME="$test_home"
    export MISE_DISABLE_TOOLS=kubectl,gh KUBECONFIG=/nonexistent
    eval "$exec_start_pre" && eval "$exec_start"
  ) >"$work_directory/output" 2>&1 || status=$?
}

scaled() { grep -c '^kubectl scale ' "$calls" || true; }

boot 0 0 2
[ "$status" -eq 0 ] || fail "boot after a free window ended $status: $(cat "$work_directory/output")"
[ "$(grep -c '^kubectl get --raw' "$calls")" -eq 3 ] || fail "the unit did not wait for the API server's third answer: $(tr '\n' ';' <"$calls")"
grep -q '^kubectl scale .*deployment/speech-gpu --replicas=1' "$calls" || fail "boot after a free window did not run the GPU voice: $(tr '\n' ';' <"$calls")"

for case in "songmaker holds the card:1 0" "speech holds the card:0 1"; do
  read -r worker voice <<<"${case#*:}"
  boot "$worker" "$voice" 0
  [ "$status" -eq 0 ] || fail "boot while ${case%%:*} ended $status: $(cat "$work_directory/output")"
  [ "$(scaled)" -eq 0 ] || fail "boot while ${case%%:*} scaled: $(tr '\n' ';' <"$calls")"
done

echo "the boot unit waited out two refused readyz calls and, after a free window, ran speech-gpu again; while songmaker or speech held the card it scaled nothing"
