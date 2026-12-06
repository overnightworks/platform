#!/usr/bin/env bash
set -eo pipefail
# Usage: mise exec -- tests/bootstrap/hooks_path_stays_unset_when_quality_cannot_install.sh
# shellcheck source=release_support.sh
source "$(dirname "${BASH_SOURCE[0]}")/release_support.sh"

# refuses <scenario> <text of the refusal> <function that makes the world>: bootstrap:hook fails with the text, installs no
# quality and leaves core.hooksPath unset. The function runs in the new world and may set hook_environment.
refuses() {
  local scenario="$1" text="$2" make_world="$3"
  hook_environment=()
  new_world "$scenario"
  "$make_world"
  if run_hook "${hook_environment[@]}" >"$scratch/$scenario.log"; then fail "$scenario: bootstrap:hook passed: $(cat "$scratch/$scenario.log")"; fi
  grep -qF "bootstrap:hook: $text" "$scratch/$scenario.log" || fail "$scenario: the task named no '$text': $(cat "$scratch/$scenario.log")"
  [ ! -e "$world/home/.local/bin/quality" ] || fail "$scenario: quality is linked"
  if env "HOME=$world/home" git config --global --get core.hooksPath; then fail "$scenario: core.hooksPath is set"; fi
  echo "$scenario: $text"
}

released() {
  add_release v9.9.9 "${1:-9.9.9}"
  pin_gate "$release_commit"
}
# A proxy nobody listens on and no redirect to the local repository, so git cannot read the tags.
tags_unreachable() {
  released
  : >"$world/home/.gitconfig"
  hook_environment=(HTTPS_PROXY=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9)
}
pin_names_no_tag() {
  released
  pin_gate 0123456789012345678901234567890123456789
}
no_wheel_set() {
  released
  rm "$world/releases/v9.9.9/requirements.txt"
}
wheel_differs_from_its_hash() {
  released
  echo changed >>"$world"/releases/v9.9.9/*.whl
}
wheel_is_another_version() {
  released 9.9.8
}

refuses the_tags_cannot_be_read "git could not read quality's tags" tags_unreachable
refuses the_pin_names_no_tag "no single release tag of quality names the gate pin" pin_names_no_tag
refuses the_release_has_no_wheel_set "$quality_url/releases/download/v9.9.9/requirements.txt cannot be downloaded" no_wheel_set
refuses the_wheel_differs_from_its_hash "uv could not install quality v9.9.9" wheel_differs_from_its_hash
refuses the_wheel_is_another_version_than_the_tag "the quality installed from $quality_url/releases/download/v9.9.9 is not version 9.9.9" wheel_is_another_version
