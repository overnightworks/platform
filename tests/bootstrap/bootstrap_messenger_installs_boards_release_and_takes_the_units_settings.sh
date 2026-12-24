#!/usr/bin/env bash
# bootstrap:messenger installs Board's messenger at the release the Component names, from that release's tag and lockfile,
# at the path the unit runs, and the installed messenger takes the unit's settings; it refuses a release without the
# command, fails when uv leaves no command there, and keeps only the current release and the one the installed unit
# names. An interrupted clone or install of the packages leaves nothing under the release's name, the next run installs a
# command that starts, and a branch named like the tag is not installed. An installed release whose command or
# interpreter is gone is refused, never reported installed.
# It takes Board's release, its packages and uv's Python from the real network. The messenger never gets a secret file,
# so it calls nobody, and systemctl is a fake, so nothing starts. A release without the command leaves the install
# unproven, which the cell warns of.
# Usage: tests/bootstrap/bootstrap_messenger_installs_boards_release_and_takes_the_units_settings.sh
set -euo pipefail
# shellcheck source=messenger_support.sh
source "$(dirname "${BASH_SOURCE[0]}")/messenger_support.sh"

# run_task [launcher...]: `mise run bootstrap:messenger` in the world; it sets `status` and `output`.
run_task() {
  status=0
  output="$(in_world "$@" mise run bootstrap:messenger 2>&1)" || status=$?
}

# name_release <release> makes the world's Component name it.
name_release() { sed -i "s/newTag: .*/newTag: $1/" "$world/repository/$component"; }

assert_refused_for_lacking_the_command() {
  [ "$status" -ne 0 ] && [[ $output == *"$1"* && $output == *board-messenger* ]] ||
    fail "the task did not refuse release $1, naming the missing command (status $status): $output"
}

# The installed messenger, run as the unit runs it, reaches its secret's file and nothing before it: it accepts every
# other setting and has called nobody, as it reads the file before its first request.
assert_the_messenger_takes_the_units_settings() {
  local secret_file exec_start refusal variables status=0
  secret_file="$(unit_variable BOARD_MESSENGER_CLIENT_SECRET_FILE)"
  secret_file="${secret_file/#%h/$world/home}"
  exec_start="$(unit_exec_start)"
  # Only a missing file below the world's home lets the messenger start, so it can find no secret to send.
  [[ $secret_file == "$world/home/"* && $secret_file != */../* && ! -e $secret_file && $exec_start == "$releases/"* ]] ||
    fail "the unit's secret file is no missing file of the cell's home or it runs no installed release; not started"
  mapfile -t variables < <(unit_variables | sed "s|%h|$world/home|g")
  refusal="$(cd "$world/home" && timeout 60 env -i "HOME=$world/home" "${variables[@]}" "$exec_start" 2>&1 >/dev/null)" ||
    status=$?
  [ "$status" -eq 1 ] && [ "$refusal" = "BOARD_MESSENGER_CLIENT_SECRET_FILE names a file that cannot be read" ] ||
    fail "the messenger ended $status, not 1 with the one line of its unreadable secret file: $refusal"
}

new_world release
release="$(component_release)"
apply_units
# Ctrl-C while git writes the files: the filter interrupts the task's process group, which setsid keeps apart from the cell's.
printf '[core]\n\tattributesFile = %s\n[filter "interrupt"]\n\tsmudge = kill -INT 0\n' "$world/attributes" >"$world/home/.gitconfig"
echo '* filter=interrupt' >"$world/attributes"
run_task setsid --wait
[ "$status" -ne 0 ] && [ ! -e "$releases/$release" ] ||
  fail "a clone interrupted while git writes the files ended $status or left $releases/$release: $output"
rm "$world/home/.gitconfig"
# The run after the interrupted one is held to everything a first run is.
run_task
# A release that the task refused stays beside its name, under .partial.
pyproject="$releases/$release/pyproject.toml"
[ -f "$pyproject" ] || pyproject="$releases/$release.partial/pyproject.toml"
[ -f "$pyproject" ] || fail "the task left no checkout of release $release (status $status): $output"
# The release's own package says whether it has the command, never the task's answer.
entry_point="$(in_world mise exec -- yq -p toml -oy '.project.scripts."board-messenger" // ""' "$pyproject")"
if [ -z "$entry_point" ]; then
  assert_refused_for_lacking_the_command "$release"
  echo "::warning::release $release declares no command board-messenger, so the task refused it and its install was not proven"
else
  [ "$status" -eq 0 ] || fail "the task ended $status for release $release, which declares the command: $output"
  assert_the_messenger_takes_the_units_settings
  run_task
  [ "$status" -eq 0 ] || fail "the task run again ended $status: $output"
  assert_the_messenger_takes_the_units_settings

  # The installed unit names another release, as between the task and the units part after a release.
  named=2000.1.1 other=2000.1.2
  mkdir "$releases/$named" "$releases/$other"
  name_release "$named"
  apply_units
  name_release "$release"
  run_task
  [ "$status" -eq 0 ] || fail "the task beside two other releases ended $status: $output"
  [ -d "$releases/$release" ] || fail "the task removed the Component's release $release"
  [ -d "$releases/$named" ] || fail "the task removed release $named, which the installed unit runs"
  [ ! -e "$releases/$other" ] || fail "the task kept release $other, which neither the Component nor the unit names"

  # uv puts its environment elsewhere, so its sync succeeds and leaves no command where the unit runs it.
  rm -rf "${releases:?}/$release"
  run_task env "UV_PROJECT_ENVIRONMENT=$world/elsewhere"
  [ "$status" -ne 0 ] && [[ $output == *"uv left no command"* ]] ||
    fail "with no command of release $release left where the unit runs it the task ended $status: $output"
  echo "release $release installs, its messenger takes the unit's settings, a second run changes neither, and only it and the release the unit names stay"
fi

new_world release_without_the_command
name_release 2026.12.24.1
mkdir -p "$releases/2000.1.1" "$releases/2000.1.2"
echo kept >"$releases/2000.1.1/file"
echo kept >"$releases/2000.1.2/file"
run_task
assert_refused_for_lacking_the_command 2026.12.24.1
[ -f "$releases/2000.1.1/file" ] && [ -f "$releases/2000.1.2/file" ] || fail "the refusal touched another release"
echo "release 2026.12.24.1, which has no command, is refused and the other releases are untouched"

new_world branch_without_the_tag
name_release 2000.1.1
stand_in_git init --quiet -b main "$world/board"
stand_in_git -C "$world/board" -c user.name=cell -c user.email=cell@example.invalid commit --quiet --allow-empty -m release
stand_in_git -C "$world/board" branch v2000.1.1
redirect_git https://github.com/overnightworks/board "$world/board"
run_task
[ "$status" -ne 0 ] && [ ! -e "$releases/2000.1.1" ] ||
  fail "with a branch v2000.1.1 and no such tag the task ended $status or left $releases/2000.1.1: $output"
echo "a branch named like the release's tag is not installed"

# The packages are cut off on a stand-in release with the command: uv, as installed up to here, then a module gone beside
# its package's metadata and Ctrl-C to the task's process group.
new_world cut_off_install
name_release 2000.1.1
apply_units
mkdir -p "$world/board/src/stand_in"
printf '%s\n' '[project]' 'name = "stand-in"' 'version = "0"' 'requires-python = ">=3.12"' \
  '[project.scripts]' 'board-messenger = "stand_in:main"' \
  '[build-system]' 'requires = ["uv_build"]' 'build-backend = "uv_build"' >"$world/board/pyproject.toml"
printf 'def main():\n    print("whole")\n' >"$world/board/src/stand_in/__init__.py"
in_world mise exec -- uv --directory "$world/board" lock --quiet
stand_in_git init --quiet -b main "$world/board"
stand_in_git -C "$world/board" add pyproject.toml uv.lock src
stand_in_git -C "$world/board" -c user.name=cell -c user.email=cell@example.invalid commit --quiet -m release
stand_in_git -C "$world/board" tag v2000.1.1
redirect_git https://github.com/overnightworks/board "$world/board"
printf '#!/bin/sh\n"%s" "$@" || exit\ncase " $* " in *" sync "*) rm -r "%s"/*/.venv/lib/python*/site-packages/stand_in && kill -INT 0 ;; esac\n' \
  "$(in_world mise which uv)" "$releases" >"$world/bin/uv"
chmod +x "$world/bin/uv"
run_task setsid --wait env MISE_DISABLE_TOOLS=aqua:astral-sh/uv
[ "$status" -ne 0 ] && [[ $output != *"is installed"* ]] ||
  fail "a task cut off among the packages ended $status: $output"
rm "$world/bin/uv"
run_task
[ "$status" -eq 0 ] || fail "the run after a cut-off install ended $status: $output"
said="$(cd "$world/home" && env -i "HOME=$world/home" "$(unit_exec_start)" 2>&1)" && [ "$said" = whole ] ||
  fail "the run after a cut-off install left a command that does not start: $said"
echo "the run after an install cut off among its packages installs a command that starts"

# A release under its name is not written again, so one that can no longer run is named for removal.
for part in board-messenger python; do
  mv "$releases/2000.1.1/.venv/bin/$part" "$world/$part"
  run_task
  [ "$status" -ne 0 ] && [[ $output == *"$releases/2000.1.1"*"remove that directory"* && $output != *"is installed"* ]] ||
    fail "with $part gone from the installed release the task ended $status: $output"
  mv "$world/$part" "$releases/2000.1.1/.venv/bin/$part"
done
echo "an installed release whose command or interpreter is gone is refused, naming the directory to remove"
