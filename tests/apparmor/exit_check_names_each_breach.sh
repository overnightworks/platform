#!/usr/bin/env bash
# containerd_template_lacks_the_stacked_peer_rules_while_the_copy_is_declared.sh passes on a template without the
# stacked-peer rules and on a removed copy, and fails, naming the breach, for a template that holds either rule while
# the copy is declared and present, a go.mod without or with several replace lines, a page that is no template and a
# mise.toml without K3S_VERSION. Its two reads of GitHub come from files here.
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
check="$(dirname "${BASH_SOURCE[0]}")/containerd_template_lacks_the_stacked_peer_rules_while_the_copy_is_declared.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
source_file=host/apparmor/cri-containerd.apparmor.d
entry_range='/^\[bootstrap.files."\/etc\/apparmor.d\/cri-containerd.apparmor.d"\]/,/^$/'

cat >"$scratch/go.mod" <<'GO'
replace (
	github.com/containerd/containerd/api => github.com/containerd/containerd/api v1.11.1
	github.com/containerd/containerd/v2 => github.com/k3s-io/containerd/v2 v2.3.7-k3s1
)
GO
cat >"$scratch/template-without-the-rules.go" <<'GO'
  signal (receive) peer=unconfined,
  signal (send,receive) peer={{.Name}},
  ptrace (trace,tracedby,read,readby) peer={{.Name}},
GO
{
  cat "$scratch/template-without-the-rules.go"
  echo '  signal (send,receive) peer={{.Name}}//&unconfined,'
} >"$scratch/template-with-the-signal-rule.go"
{
  cat "$scratch/template-without-the-rules.go"
  echo '  ptrace (trace,tracedby,read,readby) peer={{.Name}}//&unconfined,'
} >"$scratch/template-with-the-ptrace-rule.go"
{
  cat "$scratch/go.mod"
  echo '	github.com/containerd/containerd/v2 => github.com/k3s-io/containerd/v2 v2.3.8-k3s1'
} >"$scratch/go-with-two-replaces.mod"
sed "${entry_range}s/^mode = .*/&\nstate = \"absent\"/" mise.toml >"$scratch/absent.toml"
sed '/^K3S_VERSION = /d' mise.toml >"$scratch/unpinned.toml"
for mutant in absent unpinned; do cmp -s mise.toml "$scratch/$mutant.toml" && fail "the mutant mise.toml $mutant equals mise.toml"; done
export K3S_GO_MOD_FILE="$scratch/go.mod" CONTAINERD_TEMPLATE_FILE="$scratch/template-without-the-rules.go"

# expect_pass <name> <text of the output>: the check, run on the files the caller set in the environment, passes.
expect_pass() {
  local output
  output="$("$check" 2>&1)" || fail "$1: the check failed with '$output'"
  [[ $output == *"$2"* ]] || fail "$1: the check printed '$output', which lacks '$2'"
  echo "$1: $2"
}
# expect_breach <name> <text of the error>: the check, run on the files the caller set in the environment, fails naming the text.
expect_breach() {
  local output
  if output="$("$check" 2>&1)"; then fail "$1: the check passed"; fi
  [[ $output == *"::error::"*"$2"* ]] || fail "$1: the check printed '$output', which lacks '$2'"
  echo "$1: $2"
}

expect_pass "a template without the rules" "lacks the stacked-peer rules, so the copy stays"
CONTAINERD_TEMPLATE_FILE="$scratch/template-with-the-signal-rule.go" expect_breach "a template with the signal rule" \
  "holds the stacked-peer rules"
CONTAINERD_TEMPLATE_FILE="$scratch/template-with-the-ptrace-rule.go" expect_breach "a template with the ptrace rule" \
  "holds the stacked-peer rules"
CONTAINERD_TEMPLATE_FILE="$scratch/template-with-the-signal-rule.go" MISE_FILE="$scratch/absent.toml" \
  expect_pass "a template with the rules and the entry absent" "the copy is removed (entry: absent"
CONTAINERD_TEMPLATE_FILE="$scratch/template-with-the-signal-rule.go" COPY_FILE="$scratch/missing" \
  expect_pass "a template with the rules and the copy missing" "the copy is removed (entry: present, file: missing)"
K3S_GO_MOD_FILE="$scratch/go-with-two-replaces.mod" expect_breach "a go.mod with two replace lines" "holds no single replace line"
K3S_GO_MOD_FILE="$scratch/template-without-the-rules.go" expect_breach "a go.mod without a replace line" "holds no single replace line"
CONTAINERD_TEMPLATE_FILE="$scratch/go.mod" expect_breach "a page that is no template" "is no containerd apparmor template"
MISE_FILE="$scratch/unpinned.toml" expect_breach "a mise.toml without K3S_VERSION" "sets no K3S_VERSION"
