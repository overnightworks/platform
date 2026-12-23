#!/usr/bin/env bash
# keycloak:move-members <old> <new> <file> [--delete-old]: dumps keycloak to the new file, adds every member of the group
# <old> to the group <new>, verifies that none is missing and, only with --delete-old, deletes <old>. It prints counts,
# never a member; db:load-dump keycloak <file> rolls back. The dump bears <file> only once pg_restore has listed it. A
# relative <file> is the caller's, and one inside the repository's checkout is refused.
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
failure=""
report() {
  if [ -z "${attempted[*]:-}" ]; then echo "$task_name: $1; nothing moved" >&2
  else echo "$task_name: $1; mise run db:load-dump keycloak $(printf '%q' "$file") rolls back" >&2; fi
}
# fail only keeps the words, which clean_up prints, so a signal on the way out neither drops nor doubles them.
fail() { failure="$1"; exit 1; }
# shellcheck source=caller_file.sh
source "$(dirname "${BASH_SOURCE[0]}")/caller_file.sh"
# shellcheck source=clean_up.sh
source "$(dirname "${BASH_SOURCE[0]}")/clean_up.sh"
# clean_up <status> <signal>
clean_up() {
  local interrupted=interrupted
  # After a write the way back names the dump.
  [ -n "${attempted[*]:-}" ] || ! partial_file_named || interrupted="interrupted; $file holds the whole dump"
  drop_partial_file
  if [ -n "$failure" ]; then report "$failure"
  elif [ -n "$2" ]; then report "$interrupted"; fi
}
clean_up_at_end clean_up
for group in "$old_group" "$new_group"; do
  [[ $group == /* ]] || fail "$group is no group path, which starts with /"
done
resolve_caller_file "$file" || fail "$file_refusal"
# shellcheck source=keycloak_kcadm.sh
source "$(dirname "${BASH_SOURCE[0]}")/keycloak_kcadm.sh"
# shellcheck source=keycloak_realm_groups.sh
source "$(dirname "${BASH_SOURCE[0]}")/keycloak_realm_groups.sh"
# shellcheck source=dump_input.sh
source "$(dirname "${BASH_SOURCE[0]}")/dump_input.sh"
# kcadm's messages can quote a member's id.
exec {kcadm_diagnostics_fd}>/dev/null {kcadm_update_output_fd}>/dev/null
make_partial_file || fail "$file_refusal"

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

# Their messages can quote a row, so they go to the log beside the dump, never to the terminal.
log="$file.dump.log"
: >"$log" && chmod 0600 "$log"
kubectl --namespace keycloak exec postgres-0 --container postgres -- pg_dump --format=custom \
  1>&"$partial_fd" 2>"$log" ||
  fail "pg_dump failed with $(grep -c . "$log") lines in $log"
list_dump keycloak <"$partial_file" 2>>"$log" ||
  fail "pg_restore cannot list the dump, with $(grep -c . "$log") lines in $log"
name_partial_file || fail "$file_refusal"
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
