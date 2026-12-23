# shellcheck shell=bash
# Sourced by the tasks that read a person, a group or its members and write a group membership through kcadm in
# Keycloak's own container, signed in as config-cli, so no secret reaches the caller's shell. The caller sets task_name,
# realm, the functions fail (which ends the task) and, in attempted, the writes it sent or may have sent; it has
# remove_config run at its end, by an EXIT trap or clean_up_at_end, set before sign_in_kcadm runs. keycloak:agent-owner
# and keycloak:move-members name their writes on a signal through fail_on_interrupt; the other callers see to their own
# signals.
# shellcheck source=loopback_forward.sh
source "$(dirname "${BASH_SOURCE[0]}")/loopback_forward.sh"
kcadm_path=/opt/keycloak/bin/kcadm.sh
config_file=""
unreadable="Keycloak cannot be read"
# A call ends past the limit, as a hung cluster would otherwise hold the task and its clean-up; without --foreground a
# call that reads the terminal stops, and the limit with it. A clean-up, whose calls read none, empties keycloak_group:
# kubectl, a Go program, takes an ignored TERM again, so its call has to leave the group a signal reaches.
keycloak_group=(--foreground)
keycloak_exec() { timeout "${keycloak_group[@]}" -k 5 "$read_timeout_seconds" kubectl --namespace keycloak exec "$@"; }
# delete_config_file [path]: deletes the current sign-in file or the path named; returns 1 when it stays in the
# container; remove_config, which a task's clean-up runs, only reports that.
delete_config_file() {
  local file="${1:-$config_file}"
  [ -z "$file" ] || keycloak_exec deployment/keycloak --container keycloak -- rm -f -- "$file"
}
remove_config() {
  delete_config_file || echo "$task_name: could not remove $config_file in Keycloak's container" >&2
}
# fail_on_interrupt: from here a HUP, INT or TERM ends the task through fail, which names what was written. An interrupt
# says it on the task's own stderr, as it can come while a call's redirection holds stderr. mise sends a Ctrl-C twice, so
# further signals are ignored and the EXIT trap runs to its end.
fail_on_interrupt() {
  exec {task_stderr_fd}>&2
  trap interrupted HUP INT TERM
}
interrupted() {
  trap "" HUP INT TERM
  exec 2>&"$task_stderr_fd"
  fail interrupted
}
# sign_in_kcadm: kcadm signs in once with the secret in Keycloak's environment variable KC_CLI_CLIENT_SECRET, never in
# an argument list that another host user could read, and keeps its token in a private file of the container that
# remove_config deletes.
sign_in_kcadm() {
  config_file="/tmp/kcadm-$(</proc/sys/kernel/random/uuid).config"
  keycloak_exec deployment/keycloak --container keycloak -- bash -c 'umask 077 && : >"$0" &&
    KC_CLI_CLIENT_SECRET="$KC_BOOTSTRAP_ADMIN_CLIENT_SECRET" exec '"$kcadm_path"' config credentials --config "$0" \
      --server http://localhost:8080 --realm master --client "$KC_BOOTSTRAP_ADMIN_CLIENT_ID"' "$config_file" >/dev/null 2>&"$kcadm_diagnostics_fd" ||
    fail "Keycloak cannot be signed in to"
}
# kcadm_diagnostics_fd: the descriptor kcadm's diagnostics go to, a descriptor and not a path since opening /dev/stderr
# truncates the file the caller's stderr is and fails on a socket. They can quote a request URL that holds a person's id,
# so a task that never prints one opens /dev/null on a descriptor and sets that. kcadm_update_output_fd is the same for
# the output of a write, which holds nothing the task prints.
kcadm_diagnostics_fd=2
kcadm_update_output_fd=1
# kcadm <argument>...: signs in as config-cli for this call alone, in memory, so no sign-in file is made. Keycloak's
# secret reaches kcadm as KC_CLI_CLIENT_SECRET, set inside the container and never an argument. Without a file kcadm
# signs in only when an option asks for it: --alias does as a side effect, its documented use being a keystore's key, so
# its value is never read. The container's shell drops the notice kcadm prints for each sign-in and passes every other
# line of its diagnostics, and its exit status.
kcadm() {
  keycloak_exec --stdin deployment/keycloak --container keycloak -- bash -c '
    { KC_CLI_CLIENT_SECRET="$KC_BOOTSTRAP_ADMIN_CLIENT_SECRET" "$0" "$@" --no-config --server http://localhost:8080 \
        --realm master --client "$KC_BOOTSTRAP_ADMIN_CLIENT_ID" --alias sign-in 2>&1 >&3 |
      while IFS= read -r line || [ -n "$line" ]; do [[ $line == "Logging into "* ]] || printf "%s\n" "$line" >&2; done
      exit "${PIPESTATUS[0]}"
    } 3>&1' "$kcadm_path" "$@" 2>&"$kcadm_diagnostics_fd"
}
# find_person <username>: sets person_id. Keycloak's search leaves out service accounts, and a value in quotes matches a
# username, email or name exactly, so only the entries whose username is the requested one, which Keycloak stores in
# lowercase, are the person. Another user's email or name can match too and a page holds at most 100, so every page is
# read until a short one.
find_person() {
  local wanted_username="${1,,}" person_ids="" offset=0 page matched person_count
  while :; do
    page="$(kcadm get users --target-realm "$realm" --query "search=\"$1\"" --offset "$offset" --limit 100)" ||
      fail "$unreadable"
    matched="$(WANTED="$wanted_username" yq -p json -r '.[] | select(.username == strenv(WANTED)) | .id' <<<"$page")" ||
      fail "$unreadable"
    [ -z "$matched" ] || person_ids+="$matched"$'\n'
    [ "$(yq -p json 'length' <<<"$page")" -ge 100 ] || break
    offset=$((offset + 100))
  done
  person_count="$(grep -c . <<<"$person_ids" || true)"
  [ "$person_count" -gt 0 ] || fail "no person named $1 in $realm"
  [ "$person_count" = 1 ] || fail "Keycloak returned $person_count users named $1"
  person_id="${person_ids%$'\n'}"
}
# find_group <group path>: sets group_id and group_path, the path as Keycloak spells it; fails when the group is missing
# or Keycloak cannot be read.
find_group() {
  local found
  found="$(kcadm get "group-by-path$1" --target-realm "$realm" --fields id,path --format csv --noquotes)" ||
    fail "$realm holds no $1 or Keycloak cannot be read"
  group_id="${found%%,*}" group_path="${found#*,}"
}
# read_list <admin path of a list> <kcadm fields> <failure>: sets list_rows to the list, one csv line per entry with
# those fields, read a page of 100 at a time until an empty one; fails with the text when a page cannot be read.
read_list() {
  local offset=0 page
  list_rows=""
  while :; do
    page="$(kcadm get "$1" --target-realm "$realm" --fields "$2" --format csv --noquotes --offset "$offset" \
      --limit 100)" || fail "$3"
    [ -n "$page" ] || break
    list_rows+="$page"$'\n'
    offset=$((offset + 100))
  done
}
# group_members <group path> <kcadm fields>: sets member_rows to the group's members, one csv line each with those
# fields; fails when the group or its members cannot be read.
group_members() {
  local group_id group_path list_rows
  find_group "$1"
  read_list "groups/$group_id/members" "$2" "the members of $1 cannot be read"
  member_rows="$list_rows"
}
# The parent of the groups that name who may call one owner's agents, one subgroup per owner.
callers_parent=/agent-callers
# find_callers_group: sets callers_group to the path of the person's own group under callers_parent, callers_parent_id
# to the parent's id and callers_group_exists to whether the group is there. The parent's subgroups are listed, so that a
# missing group is told from an unreadable one.
find_callers_group() {
  local group_id group_path list_rows
  find_group "$callers_parent"
  callers_parent_id="$group_id" callers_group="$callers_parent/$person_id" callers_group_exists=false
  read_list "groups/$group_id/children" name "the groups under $callers_parent cannot be read"
  ! grep -qxF "$person_id" <<<"$list_rows" || callers_group_exists=true
}
# ensure_member <group path>: adds the person unless already a member, recording the write before it is sent.
ensure_member() {
  local group_id group_path member_of
  find_group "$1"
  member_of="$(kcadm get "users/$person_id/groups" --target-realm "$realm" --fields id --format csv --noquotes)" ||
    fail "$unreadable"
  ! grep -qxF "$group_id" <<<"$member_of" || return 0
  attempted+=("$username in $1")
  kcadm update "users/$person_id/groups/$group_id" --target-realm "$realm" --set "realm=$realm" \
    --set "userId=$person_id" --set "groupId=$group_id" --no-merge \
    >&"$kcadm_update_output_fd" || fail "$username could not join $1"
}
