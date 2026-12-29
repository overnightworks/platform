#!/usr/bin/env bash
# The exit of host/apparmor: reads the containerd that k3s's go.mod names in its replace line at K3S_VERSION, and fails
# once that containerd's apparmor template holds the stacked-peer rules while mise.toml still declares the copy and the
# copy exists. A declared state of absent or a missing copy counts as removed. K3S_GO_MOD_FILE and
# CONTAINERD_TEMPLATE_FILE replace the two reads of GitHub, MISE_FILE and COPY_FILE replace the repository's mise.toml
# and copy; exit_check_names_each_breach.sh sets them. The reads are of pinned refs, so only an outage of GitHub fails
# this.
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
source_file=host/apparmor/cri-containerd.apparmor.d
mise_file="${MISE_FILE:-mise.toml}"
copy_file="${COPY_FILE:-$source_file}"
yq() { mise exec -- yq -p toml -oy "$@"; }

declared_state="$(yq ".bootstrap.files | to_entries | .[] | select(.key == \"/etc/apparmor.d/cri-containerd.apparmor.d\") | .value.state // \"present\"" "$mise_file")"
if [ -z "$declared_state" ] || [ "$declared_state" = absent ] || [ ! -f "$copy_file" ]; then
  echo "the copy is removed (entry: ${declared_state:-none}, file: $([ -f "$copy_file" ] && echo present || echo missing)); nothing to end"
  exit 0
fi

k3s_version="$(yq '.env.K3S_VERSION' "$mise_file")"
[ -n "$k3s_version" ] && [ "$k3s_version" != null ] || fail "$mise_file sets no K3S_VERSION"
go_mod="$(mktemp)"
template="$(mktemp)"
trap 'rm -f "$go_mod" "$template"' EXIT
if [ -n "${K3S_GO_MOD_FILE:-}" ]; then
  cp "$K3S_GO_MOD_FILE" "$go_mod"
else
  mise exec -- gh api -X GET repos/k3s-io/k3s/contents/go.mod -f ref="$k3s_version" \
    -H 'Accept: application/vnd.github.raw' >"$go_mod" || fail "go.mod of k3s at $k3s_version could not be read"
fi

# github.com/containerd/containerd/v2 => github.com/k3s-io/containerd/v2 v2.3.7-k3s1
replace="$(sed -nE 's#^[[:space:]]*github\.com/containerd/containerd/v2 => github\.com/([^/ ]+/[^/ ]+)/v2 (v[^ ]+)[[:space:]]*$#\1 \2#p' "$go_mod")"
[ "$(wc -l <<<"$replace")" -eq 1 ] && [ -n "$replace" ] ||
  fail "go.mod of k3s at $k3s_version holds no single replace line of github.com/containerd/containerd/v2 to a GitHub fork"
read -r containerd_repository containerd_tag <<<"$replace"

if [ -n "${CONTAINERD_TEMPLATE_FILE:-}" ]; then
  cp "$CONTAINERD_TEMPLATE_FILE" "$template"
else
  mise exec -- gh api -X GET "repos/$containerd_repository/contents/contrib/apparmor/template.go" -f ref="$containerd_tag" \
    -H 'Accept: application/vnd.github.raw' >"$template" ||
    fail "the template of $containerd_repository at $containerd_tag could not be read"
fi

# A page that is no template must not read as one without the rules: the template always holds containerd's own signal rule.
grep -qF 'signal (send,receive) peer={{.Name}},' "$template" ||
  fail "the file read for $containerd_repository at $containerd_tag is no containerd apparmor template"
if grep -qE '^[[:space:]]*(signal|ptrace) .*peer=\{\{\.Name\}\}//&unconfined' "$template"; then
  fail "the template of $containerd_repository at $containerd_tag holds the stacked-peer rules, so k3s $k3s_version carries them: end $source_file as docs/runbooks/remove-a-host-part.md says"
fi
echo "the template of $containerd_repository at $containerd_tag (k3s $k3s_version) lacks the stacked-peer rules, so the copy stays"
