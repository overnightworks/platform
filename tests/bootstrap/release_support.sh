# shellcheck shell=bash
# Sourced by the cells that run `mise run bootstrap:hook` against a local stand-in for quality's release: a throwaway wheel
# set that holds a fake quality, a git repository that carries its tags, and a curl that serves the release's files from a
# directory. Each world has its own home, so no cell touches the machine's quality, hook or git configuration.
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# Found from this file, not from git: the checkout may belong to another user, whose repository git refuses to open.
repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# mise's tools and uv's Pythons stay where they are while each world replaces the home. The cells run on a bare image with
# no tool on its PATH but mise, so mise's tool directories join it, and uv never downloads a Python into the real home: the
# Python the real cell leaves is the one these cells use.
keep_mise_directories
PATH="$(mise bin-paths | paste -sd: -):$PATH"
export PATH
export UV_PYTHON_INSTALL_DIR="${UV_PYTHON_INSTALL_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/uv/python}"
export UV_PYTHON_DOWNLOADS=never
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
quality_url=https://github.com/overnightworks/quality

# quality_git <argument>...: git on the fake quality repository without the machine's git configuration, which would bring the
# operator's settings and the hook that bootstrap:hook sets there into its commits; it never runs with the world's HOME.
quality_git() {
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"
}

# new_world <name> sets `world` to a home, a ci.yml and the mise.toml of this repository, and a quality repository without tags.
new_world() {
  world="$scratch/$1"
  mkdir -p "$world/bin" "$world/releases" "$world/home/.local/share/platform/git-hooks" "$world/repository/.github/workflows" \
    "$world/repository/host/git-hooks/scripts"
  cp "$repository_root/mise.toml" "$repository_root/mise.lock" "$world/repository/"
  cp "$repository_root/host/git-hooks/scripts/git_hook" "$world/repository/host/git-hooks/scripts/"
  for hook in pre-commit pre-merge-commit; do
    install -m 755 "$repository_root/host/git-hooks/scripts/git_hook" "$world/home/.local/share/platform/git-hooks/$hook"
  done
  quality_git init --quiet -b main "$world/quality"
  quality_git -C "$world/quality" config user.name cell
  quality_git -C "$world/quality" config user.email cell@example.invalid
  printf '[url "file://%s"]\n\tinsteadOf = %s\n' "$world/quality" "$quality_url" >"$world/home/.gitconfig"
  # Serves $world/releases/<tag>/<file> for the download address of quality's release, and refuses any other address.
  {
    printf '#!/usr/bin/env bash\nreleases=%q\nrelease_url=%q\n' "$world/releases" "$quality_url/releases/download/"
    cat <<'CURL'
while [ $# -gt 1 ]; do
  [ "$1" = --output ] && output="$2"
  shift
done
file="$releases/${1#"$release_url"}"
[ "$1" != "${1#"$release_url"}" ] && [ -f "$file" ] || exit 22
cp "$file" "$output"
CURL
  } >"$world/bin/curl"
  chmod +x "$world/bin/curl"
}

# add_release <tag> <wheel version> makes the tag's commit in the world's quality repository and its wheel set in
# $world/releases/<tag>. The wheel is a hand-written quality that prints its version and ships an engine manifest whose one
# tool, gitleaks, is a script beside it. It sets `release_commit`.
add_release() {
  local tag="$1" version="$2" files="$world/releases/$1" wheel
  mkdir -p "$files" "$world/engine"
  printf '#!/bin/sh\necho gitleaks\n' >"$world/engine/gitleaks"
  chmod +x "$world/engine/gitleaks"
  wheel="$files/overnightworks_quality-$version-py3-none-any.whl"
  in_world uv --no-config run --no-project --python 3.14 python -I - "$wheel" "$version" "$world/engine" <<'PY'
import sys
import zipfile

wheel, version, engine = sys.argv[1:]
dist_info = f"overnightworks_quality-{version}.dist-info"
files = {
    "quality/__init__.py": "",
    "quality/cli.py": f"def run():\n    print('quality {version}')\n",
    "quality/mise/mise.toml": f'[tools]\ngitleaks = "path:{engine}"\n',
    "quality/mise/mise.lock": "",
    f"{dist_info}/METADATA": f"Metadata-Version: 2.1\nName: overnightworks-quality\nVersion: {version}\nRequires-Python: >=3.14\n",
    f"{dist_info}/WHEEL": "Wheel-Version: 1.0\nGenerator: cell\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
    f"{dist_info}/entry_points.txt": "[console_scripts]\nquality = quality.cli:run\n",
}
files[f"{dist_info}/RECORD"] = "".join(f"{name},,\n" for name in [*files, f"{dist_info}/RECORD"])
with zipfile.ZipFile(wheel, "w") as archive:
    for name, text in files.items():
        archive.writestr(name, text)
PY
  printf 'overnightworks-quality @ file://%s --hash=sha256:%s\n' "$wheel" "$(sha256sum "$wheel" | cut -d' ' -f1)" \
    >"$files/requirements.txt"
  quality_git -C "$world/quality" commit --quiet --allow-empty -m "$tag"
  quality_git -C "$world/quality" tag "$tag"
  release_commit="$(quality_git -C "$world/quality" rev-parse HEAD)"
}

# pin_gate <commit> writes the world's ci.yml with the gate pinned at the commit.
pin_gate() {
  printf 'jobs:\n  quality:\n    uses: overnightworks/quality/.github/workflows/gate.yml@%s\n' "$1" \
    >"$world/repository/.github/workflows/ci.yml"
}

# in_world <command>...: the command with the world's home and curl. The directories that XDG and uv derive from the home
# are unset, so that none of them leads to the machine's own home.
in_world() {
  env -u XDG_DATA_HOME -u XDG_CACHE_HOME -u XDG_CONFIG_HOME -u XDG_STATE_HOME -u XDG_BIN_HOME -u UV_TOOL_DIR -u UV_TOOL_BIN_DIR \
    -u UV_CACHE_DIR "HOME=$world/home" "PATH=$world/bin:$PATH" "$@"
}

# run_hook <variable=value>...: `mise run bootstrap:hook` in the world, with the variables; it prints the task's output and
# returns its status.
run_hook() {
  (cd "$world/repository" && in_world "MISE_TRUSTED_CONFIG_PATHS=$world/repository" "$@" mise run bootstrap:hook 2>&1)
}
