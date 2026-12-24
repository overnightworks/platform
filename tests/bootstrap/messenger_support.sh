# shellcheck shell=bash
# Sourced by the cells of Board's messenger, its unit's and bootstrap:messenger's. Each world is a home of its own with a
# copy of this repository's mise.toml, mise.lock and Board's Component, and a fake systemctl first on PATH, so no cell
# writes into the machine's own home or reaches its user manager, where an apply would restart the operator's units.
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# Found from this file, not from git: the checkout may belong to another user, whose repository git refuses to open.
repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
component=apps/board/release/kustomization.yaml
# mise's tools stay where they are while each world replaces the home.
keep_mise_directories
export PATH="$HOME/.local/bin:$PATH"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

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
# manager. The directories that XDG and uv derive from the home are unset, so that none leads to the machine's own.
in_world() {
  (cd "$world/repository" && env -u XDG_DATA_HOME -u XDG_CACHE_HOME -u XDG_CONFIG_HOME -u XDG_STATE_HOME -u XDG_BIN_HOME \
    -u UV_CACHE_DIR -u UV_PYTHON_INSTALL_DIR -u UV_PYTHON_DOWNLOADS -u UV_PROJECT_ENVIRONMENT \
    "HOME=$world/home" "PATH=$world/bin:$PATH" "XDG_RUNTIME_DIR=$world/run" \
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
