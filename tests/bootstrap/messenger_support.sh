# shellcheck shell=bash
# Sourced by the cells of Board's messenger, its unit's and bootstrap:messenger's. Each world is a home of its own with a
# copy of this repository's mise.toml, mise.lock and Board's Component, and a fake systemctl first on PATH, so no cell
# writes into the machine's own home or reaches its user manager, where an apply would restart the operator's units.
# shellcheck source=world_support.sh
source "$(dirname "${BASH_SOURCE[0]}")/world_support.sh"
component=apps/board/release/kustomization.yaml
export PATH="$HOME/.local/bin:$PATH"

# new_world <name> sets `world` to a fresh home and repository, `releases` to the directory bootstrap:messenger installs
# into and `unit_file` to the unit mise writes for the messenger.
new_world() {
  world="$scratch/$1"
  releases="$world/home/.local/share/platform/board"
  unit_file="$world/home/.config/systemd/user/dev.mise.board-messenger.service"
  mkdir -p "$world/home" "$world/bin" "$world/run" "$world/repository/${component%/*}" "$world/repository/scripts"
  cp "$repository_root/mise.toml" "$repository_root/mise.lock" "$world/repository/"
  cp "$repository_root/$component" "$world/repository/$component"
  cp "$repository_root/scripts/release_bump_component_version.sh" "$repository_root/scripts/release_bump_patterns.sh" \
    "$world/repository/scripts/"
  printf '#!/bin/sh\nexit 0\n' >"$world/bin/systemctl"
  chmod +x "$world/bin/systemctl"
  require_the_fake_systemctl
}

# in_world <command>...: the command in the world's repository with the world's home and the fake systemctl. mise skips
# every unit without DBUS_SESSION_BUS_ADDRESS, and neither that address nor the runtime directory leads to a user
# manager. The uv variables that could lead the install of bootstrap:messenger or uv's tool directory out of the world
# are unset too.
in_world() {
  (cd "$world/repository" && in_world_home -u UV_PYTHON_INSTALL_DIR -u UV_PYTHON_DOWNLOADS -u UV_PROJECT_ENVIRONMENT \
    -u UV_TOOL_BIN_DIR \
    "XDG_RUNTIME_DIR=$world/run" \
    "DBUS_SESSION_BUS_ADDRESS=unix:path=$world/run/bus" "MISE_CONFIG_DIR=$world/home/.config/mise" \
    "MISE_STATE_DIR=$world/home/.local/state/mise" "MISE_TRUSTED_CONFIG_PATHS=$world/repository" \
    "MISE_CEILING_PATHS=$world" "$@")
}

# The real systemctl would restart the operator's own units, so a cell goes on only while the fake is the one found.
require_the_fake_systemctl() {
  local found
  found="$(in_world bash -c 'command -v systemctl')"
  [ "$found" = "$world/bin/systemctl" ] || fail "systemctl is '$found', not the cell's fake; nothing was applied"
  found="$(in_world mise exec -- bash -c 'command -v systemctl')"
  [ "$found" = "$world/bin/systemctl" ] || fail "inside mise exec systemctl is '$found', not the cell's fake; nothing was applied"
}

# apply_units: the units part of the bootstrap in the world, which writes its unit files.
apply_units() {
  require_the_fake_systemctl
  in_world mise bootstrap linux systemd-units apply --yes >"$world/apply.log" 2>&1 ||
    fail "the units part failed: $(cat "$world/apply.log")"
}

# component_release: the release the world's Component names.
component_release() { in_world mise exec -- scripts/release_bump_component_version.sh "$component"; }

unit_exec_start() { sed -n 's/^ExecStart=//p' "$unit_file"; }

# unit_variables: the unit's variables as NAME=value lines, with systemd's specifiers as written.
unit_variables() { sed -n 's/^Environment="\(.*\)"$/\1/p' "$unit_file"; }

unit_variable() { unit_variables | sed -n "s/^$1=//p"; }
