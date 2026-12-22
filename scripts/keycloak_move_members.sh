#!/usr/bin/env bash
# keycloak:move-members <old> <new> <file> [--delete-old]: dumps keycloak to the new file, adds every member of the group
# <old> to the group <new>, verifies that none is missing and, only with --delete-old, deletes <old>. It prints counts,
# never a member; db:load-dump keycloak <file> rolls back. A relative <file> is the caller's, and one inside the
# repository's checkout is refused.
set -euo pipefail
umask 077
export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"
old_group="${usage_old?}" new_group="${usage_new?}" file="${usage_file?}" delete_old="${usage_delete_old:-false}"
realm_file=infrastructure/keycloak/realm.yaml
realm="$(yq '.realm' "$realm_file")"
task_name=keycloak:move-members
say() { echo "$task_name: $1"; }
# A failure before the first write to Keycloak ends in "nothing moved"; after one it names the way back.
attempted=()
fail() {
  if [ -z "${attempted[*]:-}" ]; then echo "$task_name: $1; nothing moved" >&2
  else echo "$task_name: $1; mise run db:load-dump keycloak $file rolls back" >&2; fi
  exit 1
}
for group in "$old_group" "$new_group"; do
  [[ $group == /* ]] || fail "$group is no group path, which starts with /"
done
# mise runs the task in the repository's root, so the caller's relative path is resolved where the caller stands. A dump
# of the whole database must not lie in the checkout of this public repository.
file="$(cd "${MISE_ORIGINAL_CWD?}" && realpath --canonicalize-missing -- "$file")" || fail "<file> cannot be resolved"
checkout="$(realpath -- "$(dirname "${BASH_SOURCE[0]}")/..")"
[[ $file != "$checkout"/* ]] || fail "$file lies inside the repository's checkout"
# shellcheck source=keycloak_kcadm.sh
source "$(dirname "${BASH_SOURCE[0]}")/keycloak_kcadm.sh"
# shellcheck source=keycloak_realm_groups.sh
source "$(dirname "${BASH_SOURCE[0]}")/keycloak_realm_groups.sh"
# kcadm's messages can quote a member's id.
exec {kcadm_diagnostics_fd}>/dev/null {kcadm_update_output_fd}>/dev/null
trap remove_config EXIT
# An interrupt says what every failure says, on the task's own stderr, as it can come while a call's redirection holds
# stderr. mise sends a Ctrl-C twice, so further signals are ignored and remove_config runs to its end.
exec {task_stderr_fd}>&2
# The dump this run created and pg_restore has not listed yet.
unlisted_dump=""
interrupted() {
  trap "" HUP INT TERM
  exec 2>&"$task_stderr_fd"
  [ -n "$unlisted_dump" ] || fail interrupted
  rm -f -- "$unlisted_dump"
  fail "interrupted, so $unlisted_dump is deleted"
}
trap interrupted HUP INT TERM
sign_in_kcadm

find_group "$old_group"
old_id="$group_id" old_path="$group_path"
find_group "$new_group"
new_id="$group_id"
[ "$old_id" != "$new_id" ] || fail "$old_group and $new_group are the same group"
if [ "$delete_old" = true ]; then
  declared_groups="$(realm_group_paths "$realm_file")" || fail "$realm_file cannot be read"
  ! grep -qxF "$old_path" <<<"$declared_groups" || fail "$realm_file declares $old_path, so it is not deleted"
  read_list "groups/$old_id/children" id "the subgroups of $old_group cannot be read"
  [ -z "$list_rows" ] || fail "$old_group has subgroups, which its deletion would take along"
fi

# noclobber makes the creation fail on any file that exists by then, so the file this run deletes is its own.
[ ! -e "$file" ] && (set -o noclobber && : >"$file") 2>/dev/null || fail "$file exists or cannot be created"
unlisted_dump="$file"
# Their messages can quote a row, so they go to the log beside the dump, never to the terminal.
log="$file.dump.log"
: >"$log" && chmod 0600 "$log"
# A partial dump must not look like the backup this task promises, so a failed or interrupted one is deleted.
kubectl --namespace keycloak exec postgres-0 --container postgres -- pg_dump --format=custom >>"$file" 2>"$log" ||
  { rm -f -- "$file"; fail "pg_dump failed with $(grep -c . "$log") lines in $log, so $file is deleted"; }
kubectl --namespace keycloak exec --stdin postgres-0 --container postgres -- pg_restore --list >/dev/null <"$file" \
  2>>"$log" ||
  { rm -f -- "$file"; fail "pg_restore cannot list the dump, with $(grep -c . "$log") lines in $log, so $file is deleted"; }
unlisted_dump=""
say "keycloak dumped to $file; pg_dump's and pg_restore's messages, $(grep -c . "$log") lines, are in $log"

group_members "$old_group" id
old_members="$member_rows"
for person_id in $old_members; do
  # The name ensure_member gives the write, which stands for a member whose id is not printed.
  username="a member of $old_group"
  ensure_member "$new_group"
done
group_members "$new_group" id
[ -z "$(comm -23 <(sort <<<"$old_members") <(sort <<<"$member_rows"))" ] ||
  fail "not every member of $old_group is in $new_group"
old_count="$(grep -c . <<<"$old_members" || true)" new_count="$(grep -c . <<<"$member_rows" || true)"
say "old group: $old_count members; new group: $new_count members, every one of the old group among them"
if [ "$delete_old" = true ]; then
  attempted+=("the deletion of $old_group")
  kcadm delete "groups/$old_id" --target-realm "$realm" >&"$kcadm_update_output_fd" ||
    fail "$old_group could not be deleted, its members are in $new_group"
  say "the old group is deleted"
fi
