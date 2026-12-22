#!/usr/bin/env bash
# move_members_copies_verifies_and_deletes_only_after.sh: `mise run keycloak:move-members` between throwaway groups of
# the realm of REALM_FILE, with its dump of the throwaway Keycloak's database. It copies every member, keeps the old
# group until --delete-old asks and refuses, with nothing moved, a missing group, the same group twice, an existing file
# and --delete-old on a declared group or one with subgroups. The moves dump a database that a throwaway table of random
# bytes makes larger than the buffers between kubectl and pg_restore, and a run that does not return fails the cell.
# Prints names, counts and outcomes, never a token, a secret or the dump; every throwaway user, group, table and dump is
# deleted on every exit.
set -euo pipefail
umask 077
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
namespace="$KEYCLOAK_NAMESPACE"
# shellcheck source=admin_api.sh
source "$(dirname "${BASH_SOURCE[0]}")/admin_api.sh"
# shellcheck source=../../scripts/keycloak_list_dump.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/keycloak_list_dump.sh"

old_group=/move-members-old
new_group=/move-members-new
parent_group=/move-members-parent
child_group=$parent_group/move-members-child
missing_group=/move-members-missing
declared_group=/agent-adders
ballast_table=move_members_ballast
people=(move-first move-second move-late)
scratch="$(mktemp -d "$RUNNER_TEMP/move-members.XXXXXX")"
in_postgres() { kubectl --namespace "$namespace" exec postgres-0 --container postgres -- "$@"; }
remove_throwaways() {
  local username id group
  for username in "${people[@]}"; do
    id="$(admin GET "$realm/users?exact=true&username=$username" | jq --raw-output '.[0].id // empty')" || id=""
    [ -z "$id" ] || admin DELETE "$realm/users/$id" || echo "::warning::the throwaway user $username was not deleted"
  done
  for group in "$old_group" "$new_group" "$parent_group"; do
    # A group the run moved away or never made is gone already.
    id="$(group_id_of "$group" 2>/dev/null)" || continue
    admin DELETE "$realm/groups/$id" || echo "::warning::the throwaway group $group was not deleted"
  done
  in_postgres psql --no-psqlrc --quiet --set=ON_ERROR_STOP=1 --command="DROP TABLE IF EXISTS $ballast_table" ||
    echo "::warning::the throwaway table $ballast_table was not dropped"
  rm -rf -- "$scratch" "$admin_secret_file"
  kill "$forward_pid" 2>/dev/null || true
}
trap remove_throwaways EXIT
trap 'exit 143' TERM INT

create_group() { admin POST "$realm/groups" "{\"name\": \"${1#/}\"}" >/dev/null; }
create_group "$old_group"
create_group "$new_group"
create_group "$parent_group"
admin POST "$realm/groups/$(group_id_of "$parent_group")/children" "{\"name\": \"${child_group##*/}\"}" >/dev/null
for person in "${people[@]}"; do
  admin POST "$realm/users" "$(jq --null-input --arg username "$person" '{username: $username, enabled: true,
    email: ($username + "@example.invalid"), firstName: "Probe", lastName: "Person"}')" >/dev/null
done
# join <username> <group path>
join() {
  local id
  id="$(admin GET "$realm/users?exact=true&username=$1" | jq --exit-status --raw-output '.[0].id')"
  admin PUT "$realm/users/$id/groups/$(group_id_of "$2")" >/dev/null
}
join move-first "$old_group"
join move-second "$old_group"
join move-first "$parent_group"

# group_status <group path>: the status of the admin API's read of the group.
group_status() {
  bearer_curl "$(admin_token)" --silent --output /dev/null --write-out '%{http_code}' "$local_url/admin/realms/$realm/group-by-path$1"
}
# groups_state: every group a run could touch, with its status and members.
groups_state() {
  local group status
  for group in "$old_group" "$new_group" "$parent_group" "$child_group" "$declared_group"; do
    status="$(group_status "$group")"
    if [ "$status" = 200 ]; then echo "$group $status $(members_of "$group")"; else echo "$group $status"; fi
  done
}
# move <argument>...: the command through its real entry point; sets command_status and command_output.
move() {
  command_status=0
  command_output="$(timeout --kill-after=30s 3m mise run keycloak:move-members "$@" 2>&1)" || command_status=$?
  printf '%s\n' "$command_output"
  [ "$command_status" != 124 ] && [ "$command_status" != 137 ] || fail "keycloak:move-members did not return within 3 minutes"
}
# refused_unmoved <what it is> <reason it names> <old> <new> <file> [--delete-old]
refused_unmoved() {
  local what="$1" reason="$2" before file_before=""
  shift 2
  before="$(groups_state)"
  [ ! -e "$3" ] || file_before="$(sha256sum <"$3")"
  move "$@"
  [ "$command_status" != 0 ] || fail "$what was not refused"
  grep -qF -- "$reason" <<<"$command_output" && grep -qF 'nothing moved' <<<"$command_output" ||
    fail "$what was refused without '$reason' and 'nothing moved'"
  [ "$(groups_state)" = "$before" ] || fail "$what moved or deleted something"
  if [ -n "$file_before" ]; then [ "$(sha256sum <"$3")" = "$file_before" ] || fail "$what changed the existing file"
  else [ ! -e "$3" ] || fail "$what wrote a dump"; fi
  echo "$what is refused with nothing moved"
}
refused_file="$scratch/refused.dump"
refused_unmoved "a missing old group" "holds no $missing_group" "$missing_group" "$new_group" "$refused_file"
refused_unmoved "a missing new group" "holds no $missing_group" "$old_group" "$missing_group" "$refused_file"
refused_unmoved "the same group twice" "are the same group" "$old_group" "$old_group" "$refused_file"
refused_unmoved "--delete-old on a declared group" "declares $declared_group" "$declared_group" "$new_group" "$refused_file" --delete-old
refused_unmoved "--delete-old on a group with subgroups" "has subgroups" "$parent_group" "$new_group" "$refused_file" --delete-old

# moved <file> <member count> <what it is>: the run exited 0, printed both counts, wrote a dump only its owner reads that
# pg_restore lists, and the new group holds the old one's members.
moved() {
  [ "$command_status" = 0 ] || fail "$3 failed"
  grep -qF "old group: $2 members; new group: $2 members, every one of the old group among them" <<<"$command_output" ||
    fail "$3 did not print the two counts of $2"
  [ "$(stat -c %a "$1")" = 600 ] && [ "$(stat -c %a "$1.dump.log")" = 600 ] || fail "$3 left the dump or its log readable"
  list_keycloak_dump "$namespace" <"$1" ||
    fail "pg_restore does not list the dump of $3"
}
# Random bytes do not compress, so the dump stays about as large as the 2 MiB they are.
in_postgres psql --no-psqlrc --quiet --set=ON_ERROR_STOP=1 --command="CREATE TABLE $ballast_table AS
  SELECT sha512(convert_to(random()::text || i::text, 'UTF8')) AS noise FROM generate_series(1, 32768) AS i"
dump_bytes="$(in_postgres pg_dump --format=custom | wc -c)"
[ "$dump_bytes" -ge $((1024 * 1024)) ] || fail "the dump of keycloak has $dump_bytes bytes, less than 1 MiB"
echo "a dump of keycloak has $dump_bytes bytes"
first_dump="$scratch/first.dump"
move "$old_group" "$new_group" "$first_dump"
moved "$first_dump" 2 "the first move"
# A custom-format dump starts with its table of contents, so these bytes end inside it.
! head -c 1024 "$first_dump" | list_keycloak_dump "$namespace" 2>/dev/null || fail "a dump cut short is listed"
echo "a dump cut short is not listed"
[ "$(members_of "$old_group")" = "move-first move-second" ] && [ "$(members_of "$new_group")" = "move-first move-second" ] ||
  fail "without --delete-old the groups hold '$(members_of "$old_group")' and '$(members_of "$new_group")', not both members"
echo "a move copies both members, keeps the old group and dumps keycloak at 0600"
refused_unmoved "an existing file" "exists or cannot be created" "$old_group" "$new_group" "$first_dump"

join move-late "$old_group"
move "$old_group" "$new_group" "$scratch/second.dump"
moved "$scratch/second.dump" 3 "the second move"
[ "$(members_of "$new_group")" = "move-first move-late move-second" ] || fail "the second move did not copy the member added since"
[ "$(group_status "$old_group")" = 200 ] || fail "the second move deleted the old group without --delete-old"
echo "a second move copies the member added since and keeps the old group"

move "$old_group" "$new_group" "$scratch/third.dump" --delete-old
moved "$scratch/third.dump" 3 "the move with --delete-old"
[ "$(group_status "$old_group")" = 404 ] || fail "--delete-old left the old group"
[ "$(members_of "$new_group")" = "move-first move-late move-second" ] || fail "--delete-old changed the new group's members"
echo "with --delete-old the old group goes and the new one keeps every member"
refused_unmoved "an old group that is gone" "holds no $old_group" "$old_group" "$new_group" "$refused_file" --delete-old

[ -z "$(members_of "$declared_group")" ] || fail "$declared_group gained a member"
