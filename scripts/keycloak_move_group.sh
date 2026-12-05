#!/usr/bin/env bash
# `mise run keycloak:move-group [--delete-old] <file>`: dumps keycloak to a new file (mode 0600, with pg_dump's and
# pg_restore's messages in <file>.dump.log at 0600), adds every member of /services/agent-service/api to
# /services/litellm through kcadm in Keycloak's own container signed in as config-cli, verifies the old members are a
# subset, prints the two groups' member counts, and with --delete-old deletes the old group. Every line printed is a
# name, a count or an outcome.
# Usage: scripts/keycloak_move_group.sh [--delete-old] <file>
{ set +x; } 2>/dev/null
set -euo pipefail
umask 077
export LC_ALL=C
export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"

task_name=keycloak:move-group
say() { echo "$task_name: $1"; }
failure_note="nothing written or moved"
fail() { echo "$task_name: $1; $failure_note" >&2; exit 1; }

delete_old=false
while [ "$#" -gt 0 ]; do
  case "$1" in
    --delete-old) delete_old=true; shift ;;
    --) shift; break ;;
    -*) echo "$task_name: unknown flag $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
[ "$#" -eq 1 ] && [ -n "$1" ] || { echo "usage: keycloak_move_group.sh [--delete-old] <file>" >&2; exit 2; }
file="$1"

old_group=/services/agent-service/api
new_group=/services/litellm
realm_file="${REALM_FILE:-infrastructure/keycloak/realm.yaml}"
realm="$(yq '.realm' "$realm_file")"

# shellcheck source=keycloak_kcadm.sh
source "$(dirname "${BASH_SOURCE[0]}")/keycloak_kcadm.sh"
exec {kcadm_diagnostics_fd}>/dev/null {kcadm_update_output_fd}>/dev/null
trap remove_config EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# sorted_members <member rows>: sorted lines from group_members' member_rows.
sorted_members() { [ -z "$1" ] || printf '%s' "$1" | sort; }
# missing_members <old sorted> <new sorted>: member ids present in old and absent from new.
missing_members() {
  comm -23 <( [ -z "$1" ] || printf '%s\n' "$1" ) <( [ -z "$2" ] || printf '%s\n' "$2" )
}
count() { if [ -z "$1" ]; then echo 0; else grep -c . <<<"$1"; fi; }
log_lines() { grep -c . "$1" || true; }

# noclobber makes the creation fail on any file that exists by then, so the file this run deletes is its own.
if [ -e "$file" ] || [ -L "$file" ] || ! (set -o noclobber && : >"$file") 2>/dev/null; then
  fail "$file exists or cannot be created"
fi
# Their messages can quote a row, so they go to the log beside the dump, never to the terminal.
log="$file.dump.log"
: >"$log" && chmod 0600 "$log"
failure_note="nothing moved"
# A partial dump must not look like the backup this task promises, so a failed one is deleted.
kubectl --namespace keycloak exec postgres-0 --container postgres -- pg_dump --format=custom >>"$file" 2>"$log" ||
  { rm -f -- "$file"; fail "pg_dump failed with $(log_lines "$log") lines in $log, so $file is deleted"; }
kubectl --namespace keycloak exec --stdin postgres-0 --container postgres -- pg_restore --list >/dev/null <"$file" \
  2>>"$log" || { rm -f -- "$file"; fail "pg_restore cannot list the dump, with $(log_lines "$log") lines in $log, so $file is deleted"; }
say "keycloak dumped to $file; pg_dump's and pg_restore's messages, $(log_lines "$log") lines, are in $log"

sign_in_kcadm
group_members "$old_group" id
old_id="$group_id"
old_members="$(sorted_members "$member_rows")"
group_members "$new_group" id
new_id="$group_id"
new_members="$(sorted_members "$member_rows")"

mapfile -t to_add < <(missing_members "$old_members" "$new_members")
for user_id in "${to_add[@]}"; do
  [ -n "$user_id" ] || continue
  failure_note="db:load-dump keycloak $file rolls back"
  kcadm update "users/$user_id/groups/$new_id" --target-realm "$realm" --set "realm=$realm" --set "userId=$user_id" \
    --set "groupId=$new_id" --no-merge >&"$kcadm_update_output_fd" ||
    fail "a member of $old_group could not join $new_group"
done

group_members "$new_group" id
new_members="$(sorted_members "$member_rows")"
if [ -n "$(missing_members "$old_members" "$new_members")" ]; then
  failure_note="db:load-dump keycloak $file rolls back"
  fail "not every member of $old_group is in $new_group"
fi
say "$old_group: $(count "$old_members") members; $new_group: $(count "$new_members") members, every one of $old_group among them"

if [ "$delete_old" = true ]; then
  failure_note="its members are already in $new_group"
  kcadm delete "groups/$old_id" --target-realm "$realm" >&"$kcadm_update_output_fd" ||
    fail "$old_group could not be deleted"
  say "$old_group deleted"
fi
