#!/usr/bin/env bash
set -eo pipefail
# Usage: tests/bootstrap/bootstrap_hook_installs_the_wheel_set_of_the_pinned_tag_and_moves_with_the_pin.sh
# shellcheck source=release_support.sh
source "$(dirname "${BASH_SOURCE[0]}")/release_support.sh"
new_world pin
add_release v9.9.9 9.9.9
pin_gate "$release_commit"
home="$world/home"
quality_directory="$home/.local/share/platform/quality"
hooks_directory="$home/.local/share/platform/git-hooks"

# An earlier uv tool install of quality, which the wheel set replaces.
in_world uv tool install --quiet --python 3.14 "$world"/releases/v9.9.9/*.whl
tools="$(in_world uv tool list)" || fail "uv cannot list its tools"
grep -qF overnightworks-quality <<<"$tools" || fail "the earlier uv tool install is not in place"

run_hook >"$scratch/first" || fail "bootstrap:hook failed on a fresh home: $(cat "$scratch/first")"
[ "$(readlink "$home/.local/bin/quality")" = "$quality_directory/v9.9.9/venv/bin/quality" ] ||
  fail "~/.local/bin/quality does not link to the venv of v9.9.9"
[ "$("$home/.local/bin/quality")" = "quality 9.9.9" ] || fail "the linked quality is not the one the wheel set holds"
grep -qx 'v9.9.9 [0-9a-f]\{64\}' "$quality_directory/v9.9.9/receipt" || fail "the receipt names no tag and sha256 of requirements.txt"
tools="$(in_world uv tool list)" || fail "uv cannot list its tools"
! grep -qF overnightworks-quality <<<"$tools" || fail "the earlier uv tool install is still there"
[ "$(in_world git config --global --get core.hooksPath)" = "$hooks_directory" ] || fail "core.hooksPath is not $hooks_directory"

list_state() { find "$home" -path "$home/.cache" -prune -o \( -type d -printf '%y %p\n' \) -o \( -printf '%y %p %s %T@\n' \); }
list_state | sort >"$scratch/before"
run_hook >"$scratch/second" || fail "the second bootstrap:hook failed: $(cat "$scratch/second")"
grep -qF 'quality v9.9.9 is installed' "$scratch/second" || fail "the second run installed again: $(cat "$scratch/second")"
list_state | sort | diff "$scratch/before" - || fail "the second run changed the home"

add_release v9.9.10 9.9.10
pin_gate "$release_commit"
run_hook >"$scratch/moved" || fail "bootstrap:hook failed at the moved pin: $(cat "$scratch/moved")"
[ "$("$home/.local/bin/quality")" = "quality 9.9.10" ] || fail "the link does not run the release the moved pin names"
[ "$(find "$quality_directory" -mindepth 1 -maxdepth 1 -printf '%f\n')" = v9.9.10 ] || fail "the earlier release's directory stays"
