#!/usr/bin/env bash
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
hooks_directory="$HOME/.local/share/platform/git-hooks"
mise run bootstrap:hook
# The gate's pin and the release it names, read from the workflow's text, not through the task's own yq call.
gate="$(sed -n 's|^ *uses: overnightworks/quality/\.github/workflows/gate\.yml@\([0-9a-f]\{40\}\) # \(v[0-9.]*\)$|\1 \2|p' .github/workflows/ci.yml)"
[[ $gate =~ ^[0-9a-f]{40}\ v[0-9.]+$ ]] || fail "ci.yml holds no single full-commit pin of quality's gate with its release: '$gate'"
tag="${gate#* }"
quality --help >/dev/null || fail "quality does not start"
# quality runs as its pinned commit only where the installer recorded the release's download address (quality's PIN-51).
venv="$(dirname "$(dirname "$(readlink -f "$HOME/.local/bin/quality")")")"
"$venv/bin/python" -I -c 'import importlib.metadata; print(importlib.metadata.distribution("overnightworks-quality").read_text("direct_url.json"))' |
  grep -qF "https://github.com/overnightworks/quality/releases/download/$tag/" ||
  fail "the installer's record of quality does not name the release $tag"
tools="$(mise exec -- uv tool list)" || fail "uv cannot list its tools"
! grep -qF overnightworks-quality <<<"$tools" || fail "uv still holds an install of quality"
[ "$(git config --global --get core.hooksPath)" = "$hooks_directory" ] || fail "core.hooksPath does not name $hooks_directory"
