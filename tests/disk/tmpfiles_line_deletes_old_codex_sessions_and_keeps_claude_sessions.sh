#!/usr/bin/env bash
# Spec: OPS-10, OPS-12, OPS-112. A cluster-free cell: the committed tmpfiles file, run on a throwaway home with the
# service's own flags, deletes old Codex sessions and compile-cache files and keeps newer ones and Claude's sessions.
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
command -v systemd-tmpfiles >/dev/null || apt-get install --yes --no-install-recommends systemd >/dev/null
export PATH="$HOME/.local/bin:$PATH"
# Every cleaning line's age is shortened to seconds, since a session's creation time cannot be set back, so a line that
# cleans Claude's sessions deletes them here; the compile-cache line, judged by a time the test sets, runs as committed.
# Types and paths stay as committed.
age_seconds=3
line="$(grep '^e %h/.codex/sessions ' host/disk/user-tmpfiles.conf)"
test_home="$(mktemp -d)"
config="$test_home/disk.conf"
sed -E "\|node-compile-cache|!s/^([a-zA-Z].*) [^ -][^ ]*\$/\1 ${age_seconds}s/" host/disk/user-tmpfiles.conf >"$config"
grep -qE "^e %h/.codex/sessions .* ${age_seconds}s\$" "$config" || fail "the line '$line' sets no age"
sessions_dir="$test_home$(awk '{ print $2 }' <<<"$line" | sed 's|^%h||')"
mkdir -p "$sessions_dir/2026/10/01" "$test_home/.claude/projects/p"
echo old >"$sessions_dir/2026/10/01/old.jsonl"
echo old >"$test_home/.claude/projects/p/old-session.jsonl"
# A compile-cache file is judged by its modification time alone, so one written long ago and read now still goes.
compile_dir="$test_home/.cache/node-compile-cache/v"
mkdir -p "$compile_dir"
echo old >"$compile_dir/written-8-days-ago"
echo new >"$compile_dir/written-yesterday"
touch -m -d '8 days ago' "$compile_dir/written-8-days-ago" "$test_home/.claude/projects/p/old-session.jsonl"
touch -m -d '1 day ago' "$compile_dir/written-yesterday"
touch -a "$compile_dir/written-8-days-ago"
# Read before the files' ages start to matter, so a slow start of mise cannot age the newer file.
# The flags are the service's own; only the configuration's path and the home directory are the test's.
exec_start="$(mise exec -- yq -p toml -oy '.bootstrap.linux.systemd.units.user-tmpfiles-clean.exec_start' mise.toml)"
mapfile -t service_flags < <(tr ' ' '\n' <<<"$exec_start" | grep -- '^--')
[ "${#service_flags[@]}" -gt 0 ] || fail "the service's ExecStart '$exec_start' holds no flag"
sleep $((age_seconds + 2))
mkdir -p "$sessions_dir/2026/11/08"
echo new >"$sessions_dir/2026/11/08/new.jsonl"
HOME="$test_home" systemd-tmpfiles "${service_flags[@]}" "$config"
[ ! -e "$sessions_dir/2026/10" ] || fail "the clean kept $(find "$sessions_dir/2026/10" | tr '\n' ' ')"
[ -f "$sessions_dir/2026/11/08/new.jsonl" ] || fail "the clean deleted the session younger than ${age_seconds}s"
[ -f "$test_home/.claude/projects/p/old-session.jsonl" ] || fail "the clean deleted a Claude session"
[ ! -e "$compile_dir/written-8-days-ago" ] || fail "the clean kept a compile-cache file written 8 days ago and read now"
[ -f "$compile_dir/written-yesterday" ] || fail "the clean deleted a compile-cache file written yesterday"
echo "the Codex line at ${age_seconds}s deleted the older session with its emptied directories and kept the newer one," \
  "the compile-cache line deleted the file written 8 days ago and kept yesterday's, and the Claude session stayed"
