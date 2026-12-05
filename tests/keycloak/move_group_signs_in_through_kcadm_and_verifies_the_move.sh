#!/usr/bin/env bash
# Drive `mise run keycloak:move-group` against a fake kubectl whose postgres and kcadm answer from state files, proving
# every ruled outcome without a cluster: an existing dump file is refused with nothing called; a failed pg_dump or
# pg_restore deletes only its own file and keeps the 0600 log without touching Keycloak; a move creates the dump and log
# at 0600, signs in once through scripts/keycloak_kcadm.sh without any secret in arguments, reads paginated members,
# adds only missing members of /services/agent-service/api to /services/litellm, verifies the subset, prints counts,
# deletes the old group only with --delete-old, removes the sign-in config file on every exit, names rollback on write
# or verification failures, and leaks neither a user id nor dump or log content.
# Usage: mise exec -- tests/keycloak/move_group_signs_in_through_kcadm_and_verifies_the_move.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
work_directory="$(mktemp -d)"
trap 'rm -rf "$work_directory"' EXIT
fake_bin="$work_directory/bin"
mkdir "$fake_bin"

user_already=11111111-1111-1111-1111-111111111111
user_to_move_1=22222222-2222-2222-2222-222222222222
user_to_move_2=33333333-3333-3333-3333-333333333333
user_new_only=44444444-4444-4444-4444-444444444444
dump_secret="SECRET-ROW-FROM-PG-DUMP"
log_secret="SECRET-ROW-FROM-DUMP-LOG"

# Fake kubectl for postgres-0 (pg_dump / pg_restore) and deployment/keycloak (sign-in, kcadm, rm).
cat >"$fake_bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
arguments=("$@")
printf '%s\n' "${arguments[*]}" >>"$FAKE_STATE/kubectl-calls"

for argument in "${arguments[@]}"; do
  if [ "$argument" = --secret ]; then
    echo "fake kubectl: a secret in the arguments" >&2
    exit 1
  fi
done

case " ${arguments[*]} " in
  *" postgres-0 --container postgres -- pg_dump --format=custom "*)
    if [ "${FAKE_PG_DUMP_LOG:-}" = yes ]; then
      printf 'pg_dump: %s\n' "$FAKE_LOG_SECRET" >&2
    fi
    if [ "${FAKE_FAIL_STEP:-}" = pg_dump ]; then
      printf 'partial-%s\n' "$FAKE_DUMP_SECRET"
      exit 1
    fi
    printf 'CUSTOM-DUMP-%s\n' "$FAKE_DUMP_SECRET"
    exit 0 ;;
  *" postgres-0 --container postgres -- pg_restore --list "*)
    cat >/dev/null
    if [ "${FAKE_PG_RESTORE_LOG:-}" = yes ]; then
      printf 'pg_restore: %s\n' "$FAKE_LOG_SECRET" >&2
    fi
    if [ "${FAKE_FAIL_STEP:-}" = pg_restore ]; then exit 1; fi
    echo "1; 1234 TABLE public users"
    exit 0 ;;
  *" rm -f -- "*)
    echo "${arguments[-1]}" >>"$FAKE_STATE/config-removed"
    exit 0 ;;
  *" bash -c "*"config credentials"*)
    echo signed-in >>"$FAKE_STATE/sign-in-calls"
    if [[ "${arguments[*]}" != *KC_CLI_CLIENT_SECRET=* ]]; then
      echo "fake kubectl: sign-in did not pass KC_CLI_CLIENT_SECRET in environment" >&2
      exit 1
    fi
    if [ "${FAKE_FAIL_STEP:-}" = sign_in ]; then exit 1; fi
    echo "${arguments[-1]}" >"$FAKE_STATE/config-file"
    exit 0 ;;
esac

found_kcadm=false
for index in "${!arguments[@]}"; do
  if [ "${arguments[$index]}" = /opt/keycloak/bin/kcadm.sh ]; then
    found_kcadm=true
    break
  fi
done
if [ "$found_kcadm" != true ]; then
  echo "fake kubectl: unexpected call: ${arguments[*]}" >&2
  exit 1
fi

kcadm_arguments=("${arguments[@]:$((index + 1))}")
if [ "${#kcadm_arguments[@]}" -lt 2 ] || [ "${kcadm_arguments[-2]}" != --config ]; then
  echo "fake kubectl: kcadm call without --config" >&2
  exit 1
fi
expected_config="$(cat "$FAKE_STATE/config-file")"
if [ "${kcadm_arguments[-1]}" != "$expected_config" ]; then
  echo "fake kubectl: kcadm config ${kcadm_arguments[-1]} != $expected_config" >&2
  exit 1
fi
kcadm_cmd="${kcadm_arguments[*]::${#kcadm_arguments[@]}-2}"

# Print a 100-item-style page using 1 item per page offset 0 / 100 when FAKE_PAGINATE=yes.
emit_members_page() {
  local members_file="$1" offset="$2"
  if [ "${FAKE_PAGINATE:-no}" = yes ]; then
    if [ "$offset" = 0 ]; then
      sed -n '1p' "$members_file"
    elif [ "$offset" = 100 ]; then
      sed -n '2,$p' "$members_file"
    fi
  else
    if [ "$offset" = 0 ]; then
      cat "$members_file"
    fi
  fi
}

case "$kcadm_cmd" in
  "get group-by-path/services/agent-service/api --target-realm "*)
    [ "${FAKE_FAIL_STEP:-}" != old_group ] || exit 1
    echo old-group-id ;;
  "get group-by-path/services/litellm --target-realm "*)
    [ "${FAKE_FAIL_STEP:-}" != new_group ] || exit 1
    echo new-group-id ;;
  "get groups/old-group-id/members --target-realm "*)
    [ "${FAKE_FAIL_STEP:-}" != old_members ] || exit 1
    offset="$(sed -n 's/.*--offset \([0-9][0-9]*\).*/\1/p' <<<"$kcadm_cmd")"
    emit_members_page "$FAKE_STATE/old-members" "$offset" ;;
  "get groups/new-group-id/members --target-realm "*)
    if [ "${FAKE_FAIL_STEP:-}" = new_members_verify ] && [ -e "$FAKE_STATE/updated-once" ]; then exit 1; fi
    [ "${FAKE_FAIL_STEP:-}" != new_members ] || exit 1
    offset="$(sed -n 's/.*--offset \([0-9][0-9]*\).*/\1/p' <<<"$kcadm_cmd")"
    emit_members_page "$FAKE_STATE/new-members" "$offset" ;;
  "update users/"*"/groups/new-group-id --target-realm "*)
    user_id="$(sed -n 's|^update users/\([^/]*\)/groups/new-group-id .*|\1|p' <<<"$kcadm_cmd")"
    echo "$user_id" >>"$FAKE_STATE/added-users"
    touch "$FAKE_STATE/updated-once"
    if [ "${FAKE_FAIL_STEP:-}" = update ]; then
      echo "Resource error for url: http://localhost:8080/admin/realms/hallucinai/users/$user_id/groups/new-group-id" >&2
      exit 1
    fi
    if [ "${FAKE_DROP_VERIFY:-no}" != yes ]; then
      echo "$user_id" >>"$FAKE_STATE/new-members"
    fi ;;
  "delete groups/old-group-id --target-realm "*)
    echo "old-group-id" >>"$FAKE_STATE/deleted-groups"
    [ "${FAKE_FAIL_STEP:-}" != delete_old ] || exit 1 ;;
  *)
    echo "fake kubectl: unexpected kcadm call: $kcadm_cmd" >&2
    exit 1 ;;
esac
FAKE
chmod +x "$fake_bin/kubectl"

export PATH="$fake_bin:$PATH" MISE_DISABLE_TOOLS=kubectl,flux,flux2 KUBECONFIG=/nonexistent
export FAKE_DUMP_SECRET="$dump_secret" FAKE_LOG_SECRET="$log_secret"
[ "$(command -v kubectl)" = "$fake_bin/kubectl" ] || fail "kubectl on PATH is not the fake"

# setup_case <name> <old members newline-separated> <new members newline-separated>
setup_case() {
  export FAKE_STATE="$work_directory/state-$1"
  mkdir "$FAKE_STATE"
  : >"$FAKE_STATE/kubectl-calls"
  : >"$FAKE_STATE/sign-in-calls"
  : >"$FAKE_STATE/added-users"
  : >"$FAKE_STATE/deleted-groups"
  if [ -n "$2" ]; then printf '%s\n' "$2" >"$FAKE_STATE/old-members"; else : >"$FAKE_STATE/old-members"; fi
  if [ -n "$3" ]; then printf '%s\n' "$3" >"$FAKE_STATE/new-members"; else : >"$FAKE_STATE/new-members"; fi
  dump_file="$work_directory/dump-$1.sql"
  output_file="$work_directory/output-$1"
  unset FAKE_FAIL_STEP FAKE_PG_DUMP_LOG FAKE_PG_RESTORE_LOG FAKE_PAGINATE FAKE_DROP_VERIFY
}

show_output() { sed 's/^/  /' "$output_file" >&2; }

check_no_leaks() {
  local secret output
  output="$(cat "$output_file")"
  for secret in "$user_already" "$user_to_move_1" "$user_to_move_2" "$user_new_only" "$dump_secret" "$log_secret"; do
    case "$output" in
      *"$secret"*) show_output; fail "$1: output leaked sensitive value" ;;
    esac
  done
}

run_task() {
  local case_name="$1"
  shift
  status=0
  (cd "$repository_root" && mise run keycloak:move-group "$@") >"$output_file" 2>&1 || status=$?
  check_no_leaks "$case_name"
}

assert_mode_0600() {
  local mode
  mode="$(stat -c '%a' "$1")"
  [ "$mode" = 600 ] || fail "$2: $1 has mode $mode, not 600"
}

assert_signed_in_once_and_cleaned() {
  local sign_ins
  sign_ins="$(grep -c . "$FAKE_STATE/sign-in-calls" || true)"
  [ "$sign_ins" = 1 ] || { show_output; fail "$1: expected 1 kcadm sign-in, saw $sign_ins"; }
  [ -s "$FAKE_STATE/config-removed" ] || { show_output; fail "$1: kcadm config file was not removed"; }
}

# 1. Existing dump file is refused with nothing called and the existing file untouched.
setup_case existing-file "" ""
printf 'pre-existing\n' >"$dump_file"
run_task existing-file "$dump_file"
[ "$status" != 0 ] || { show_output; fail "existing-file exited 0"; }
grep --quiet 'exists or cannot be created; nothing written or moved' "$output_file" ||
  { show_output; fail "existing-file did not report refusal with nothing written or moved"; }
[ "$(cat "$dump_file")" = "pre-existing" ] || fail "existing-file modified the existing file"
[ ! -s "$FAKE_STATE/kubectl-calls" ] || fail "existing-file called kubectl"
echo "existing dump file is refused before any call"

# 2. Failed pg_dump deletes its own dump file, keeps the 0600 log, never touches Keycloak.
setup_case pg-dump-fails "" ""
export FAKE_FAIL_STEP=pg_dump FAKE_PG_DUMP_LOG=yes
run_task pg-dump-fails "$dump_file"
[ "$status" != 0 ] || { show_output; fail "pg-dump-fails exited 0"; }
[ ! -e "$dump_file" ] || fail "pg-dump-fails left a partial dump behind"
assert_mode_0600 "$dump_file.dump.log" pg-dump-fails
grep --quiet "pg_dump failed with 1 lines in $dump_file.dump.log, so $dump_file is deleted; nothing moved" "$output_file" ||
  { show_output; fail "pg-dump-fails did not report log count, deletion and nothing moved"; }
[ ! -s "$FAKE_STATE/sign-in-calls" ] || fail "pg-dump-fails signed in to Keycloak"
echo "failed pg_dump deletes its own file, keeps 0600 log and skips Keycloak"

# 3. Failed pg_restore --list deletes the dump file, keeps the 0600 log, never touches Keycloak.
setup_case pg-restore-fails "" ""
export FAKE_FAIL_STEP=pg_restore FAKE_PG_DUMP_LOG=yes FAKE_PG_RESTORE_LOG=yes
run_task pg-restore-fails "$dump_file"
[ "$status" != 0 ] || { show_output; fail "pg-restore-fails exited 0"; }
[ ! -e "$dump_file" ] || fail "pg-restore-fails left an unlistable dump behind"
assert_mode_0600 "$dump_file.dump.log" pg-restore-fails
grep --quiet "pg_restore cannot list the dump, with 2 lines in $dump_file.dump.log, so $dump_file is deleted; nothing moved" "$output_file" ||
  { show_output; fail "pg-restore-fails did not report log count, deletion and nothing moved"; }
[ ! -s "$FAKE_STATE/sign-in-calls" ] || fail "pg-restore-fails signed in to Keycloak"
echo "failed pg_restore deletes its own file, keeps 0600 log and skips Keycloak"

# 4. Happy path without --delete-old: paginated reads, adds only missing members, verifies subset, keeps old group.
setup_case move-only "$user_to_move_2"$'\n'"$user_already"$'\n'"$user_to_move_1" "$user_new_only"$'\n'"$user_already"
export FAKE_PAGINATE=yes
run_task move-only "$dump_file"
[ "$status" = 0 ] || { show_output; fail "move-only failed with exit $status"; }
assert_mode_0600 "$dump_file" move-only
assert_mode_0600 "$dump_file.dump.log" move-only
assert_signed_in_once_and_cleaned move-only
grep --quiet "keycloak dumped to $dump_file; pg_dump's and pg_restore's messages, 0 lines, are in $dump_file.dump.log" "$output_file" ||
  { show_output; fail "move-only did not print dump summary with 0 log lines"; }
grep --quiet '/services/agent-service/api: 3 members; /services/litellm: 4 members, every one of /services/agent-service/api among them' "$output_file" ||
  { show_output; fail "move-only did not print expected member counts"; }
added="$(sort "$FAKE_STATE/added-users")"
expected_added="$(printf '%s\n%s' "$user_to_move_1" "$user_to_move_2" | sort)"
[ "$added" = "$expected_added" ] || fail "move-only added '$added', expected '$expected_added'"
[ ! -s "$FAKE_STATE/deleted-groups" ] || fail "move-only deleted the old group without --delete-old"
echo "move without --delete-old signs in once via kcadm, adds missing paginated members, verifies counts and cleans up"

# 5. Happy path with --delete-old (and all members already present -> zero updates).
setup_case delete-old "$user_already" "$user_already"$'\n'"$user_new_only"
run_task delete-old --delete-old "$dump_file"
[ "$status" = 0 ] || { show_output; fail "delete-old failed with exit $status"; }
assert_signed_in_once_and_cleaned delete-old
[ ! -s "$FAKE_STATE/added-users" ] || fail "delete-old wrote memberships when all members were already present"
[ "$(cat "$FAKE_STATE/deleted-groups")" = old-group-id ] || fail "delete-old did not delete the old group"
grep --quiet '/services/agent-service/api deleted' "$output_file" ||
  { show_output; fail "delete-old did not print deletion confirmation"; }
echo "move with --delete-old verifies subset and deletes the old group"

# 6. Sign-in failure after dump reports nothing moved and cleans up config file.
setup_case sign-in-fails "" ""
export FAKE_FAIL_STEP=sign_in
run_task sign-in-fails "$dump_file"
[ "$status" != 0 ] || { show_output; fail "sign-in-fails exited 0"; }
grep --quiet 'Keycloak cannot be signed in to; nothing moved' "$output_file" ||
  { show_output; fail "sign-in-fails did not report nothing moved"; }
[ -s "$FAKE_STATE/config-removed" ] || { show_output; fail "sign-in-fails did not attempt config cleanup"; }
echo "sign-in failure reports nothing moved and cleans up config file"

# 7. Unreadable group before writes reports nothing moved and cleans up config file.
setup_case missing-old-group "" ""
export FAKE_FAIL_STEP=old_group
run_task missing-old-group "$dump_file"
[ "$status" != 0 ] || { show_output; fail "missing-old-group exited 0"; }
assert_signed_in_once_and_cleaned missing-old-group
grep --quiet 'holds no /services/agent-service/api or Keycloak cannot be read; nothing moved' "$output_file" ||
  { show_output; fail "missing-old-group did not report missing group and nothing moved"; }
echo "missing old group fails with nothing moved and removes config file"

# 8. Failed membership update names rollback, hides user id from kcadm stderr, and removes config file.
setup_case update-fails "$user_to_move_1" ""
export FAKE_FAIL_STEP=update
run_task update-fails "$dump_file"
[ "$status" != 0 ] || { show_output; fail "update-fails exited 0"; }
assert_signed_in_once_and_cleaned update-fails
grep --quiet "a member of /services/agent-service/api could not join /services/litellm; db:load-dump keycloak $dump_file rolls back" "$output_file" ||
  { show_output; fail "update-fails did not name rollback"; }
echo "failed membership update names rollback, leaks no user id and removes config file"

# 9. Failed subset verification names rollback, does not delete old group even with --delete-old, and removes config file.
setup_case verify-fails "$user_to_move_1" ""
export FAKE_DROP_VERIFY=yes
run_task verify-fails --delete-old "$dump_file"
[ "$status" != 0 ] || { show_output; fail "verify-fails exited 0"; }
assert_signed_in_once_and_cleaned verify-fails
grep --quiet "not every member of /services/agent-service/api is in /services/litellm; db:load-dump keycloak $dump_file rolls back" "$output_file" ||
  { show_output; fail "verify-fails did not name rollback"; }
[ ! -s "$FAKE_STATE/deleted-groups" ] || fail "verify-fails deleted the old group despite failed verification"
echo "failed verification names rollback, skips delete-old and removes config file"

# 10. Failed --delete-old reports members are already in new group and removes config file.
setup_case delete-fails "$user_already" "$user_already"
export FAKE_FAIL_STEP=delete_old
run_task delete-fails --delete-old "$dump_file"
[ "$status" != 0 ] || { show_output; fail "delete-fails exited 0"; }
assert_signed_in_once_and_cleaned delete-fails
grep --quiet '/services/agent-service/api could not be deleted; its members are already in /services/litellm' "$output_file" ||
  { show_output; fail "delete-fails did not report members are already in /services/litellm"; }
echo "failed --delete-old reports members already moved and removes config file"

# 11. Empty old group completes with 0 members moved and reports 0 members.
setup_case empty-old "" "$user_new_only"
run_task empty-old "$dump_file"
[ "$status" = 0 ] || { show_output; fail "empty-old failed with exit $status"; }
assert_signed_in_once_and_cleaned empty-old
[ ! -s "$FAKE_STATE/added-users" ] || fail "empty-old wrote memberships for an empty old group"
grep --quiet '/services/agent-service/api: 0 members; /services/litellm: 1 members, every one of /services/agent-service/api among them' "$output_file" ||
  { show_output; fail "empty-old did not report 0 and 1 members"; }
echo "empty old group succeeds with zero updates and reports 0 members"

# 12. Failed verification read-back after a write names rollback and removes config file.
setup_case verify-read-fails "$user_to_move_1" ""
export FAKE_FAIL_STEP=new_members_verify
run_task verify-read-fails "$dump_file"
[ "$status" != 0 ] || { show_output; fail "verify-read-fails exited 0"; }
assert_signed_in_once_and_cleaned verify-read-fails
grep --quiet "the members of /services/litellm cannot be read; db:load-dump keycloak $dump_file rolls back" "$output_file" ||
  { show_output; fail "verify-read-fails did not name rollback"; }
echo "failed verification read-back after a write names rollback and removes config file"
