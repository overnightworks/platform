# shellcheck shell=bash
# Sourced by the support files of the cells whose worlds are each a home of their own, so that no cell writes into the
# machine's own home. The sourcing file's new_world sets `world` to such a world, with its home and its `bin`.
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# Found from this file, not from git: the checkout may belong to another user, whose repository git refuses to open.
repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# mise's tools stay where they are while each world replaces the home.
keep_mise_directories
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

# in_world_home <env argument>...: env with the world's home and its `bin` first on PATH; the arguments are the caller's
# own unsets and variables, then the command. The directories that XDG and uv derive from the home are unset, so that none
# of them leads to the machine's own home.
in_world_home() {
  env -u XDG_DATA_HOME -u XDG_CACHE_HOME -u XDG_CONFIG_HOME -u XDG_STATE_HOME -u XDG_BIN_HOME \
    -u UV_CACHE_DIR "HOME=$world/home" "PATH=$world/bin:$PATH" env "$@"
}

# stand_in_git <argument>...: git on a stand-in repository without the machine's git configuration, which would bring the
# operator's settings and the hook that bootstrap:hook sets there into its commits; it never runs with the world's HOME.
stand_in_git() {
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"
}

# redirect_git <url> <directory>: git in the world reaches the directory's repository at the address.
redirect_git() {
  printf '[url "file://%s"]\n\tinsteadOf = %s\n' "$2" "$1" >>"$world/home/.gitconfig"
}
