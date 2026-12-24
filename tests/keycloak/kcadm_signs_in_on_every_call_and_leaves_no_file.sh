#!/usr/bin/env bash
# Spec: OPS-74, OPS-109.
# kcadm_signs_in_on_every_call_and_leaves_no_file.sh: kcadm() of scripts/keycloak_kcadm.sh against the Keycloak of
# KEYCLOAK_NAMESPACE. A read and a write with its body on stdin work, say nothing of their sign-in, print no secret and
# leave no new file in the container's /tmp or in kcadm's directory in its home. With a wrong client secret a task's first
# call ends non-zero and says why, and neither it nor kcadm's own message holds the sent or the right secret or the
# person's id. The write set_enabled of scripts/live_check.sh sends, both ways, to a throwaway person with an attribute, a
# group and a required action changes `enabled` and `requiredActions` and nothing else. The throwaway group and person are
# deleted on every exit.
set -euo pipefail
umask 077
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
namespace="$KEYCLOAK_NAMESPACE"
# shellcheck source=admin_api.sh
source "$(dirname "${BASH_SOURCE[0]}")/admin_api.sh"
# shellcheck source=../../scripts/keycloak_kcadm.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/keycloak_kcadm.sh"
group=/kcadm-signs-in
throwaway_person=kcadm-signs-in-person
person="$(yq '.users[] | select(.serviceAccountClientId == null) | .username' "$REALM_FILE")"
scratch="$(mktemp -d "$RUNNER_TEMP/kcadm-signs-in.XXXXXX")"
remove_throwaways() {
  local status=$? id
  [ "$status" = 0 ] || [ ! -s "$scratch/diagnostics" ] || cat "$scratch/diagnostics"
  # Looked up here, since a create_person that fails after its request leaves the person with no id read.
  if id="$(person_id "$throwaway_person" 2>/dev/null)" && [ "$id" != null ]; then
    admin DELETE "$realm/users/$id" || echo "::warning::the throwaway person $throwaway_person was not deleted"
  fi
  if id="$(group_id_of "$group" 2>/dev/null)"; then
    admin DELETE "$realm/groups/$id" || echo "::warning::the throwaway group $group was not deleted"
  fi
  rm -rf -- "$scratch" "$admin_secret_file"
  kill "$forward_pid" 2>/dev/null || true
}
trap remove_throwaways EXIT
trap 'exit 143' TERM INT

in_keycloak() { kubectl --namespace "$namespace" exec deployment/keycloak --container keycloak -- "$@"; }
# container_files: what a sign-in could leave in Keycloak's container: all under /tmp and under kcadm's directory in the
# home of the container's user.
container_files() {
  in_keycloak bash -c 'shopt -s dotglob globstar nullglob; printf "%s\n" /tmp/** "$HOME"/.keycloak/**' | LC_ALL=C sort
}
# files_since <listing>: the files that stand in the container now and did not then.
files_since() {
  local now
  now="$(container_files)" || return 1
  LC_ALL=C comm -13 <(printf '%s\n' "$1") <(printf '%s\n' "$now")
}

before="$(container_files)"
kept=/tmp/kcadm-signs-in-control
in_keycloak bash -c ': >"$0"' "$kept"
grep -qxF "$kept" <<<"$(files_since "$before")" || fail "the listing does not show the new file $kept"
in_keycloak rm -- "$kept"

before="$(container_files)"
find_person "$person" 2>"$scratch/diagnostics"
printf '{"name": "%s"}' "${group#/}" | kcadm create groups --target-realm "$realm" --file - >/dev/null 2>>"$scratch/diagnostics" ||
  fail "kcadm could not create $group from a body on stdin"
find_group "$group" 2>>"$scratch/diagnostics"
[ "$group_id" = "$(group_id_of "$group")" ] || fail "kcadm reads $group back as another group"
! grep -q 'Logging into' "$scratch/diagnostics" || fail "kcadm's sign-in notice reached the caller"
# The exit prints the diagnostics, so they are emptied before the failure.
! grep -qF -f "$admin_secret_file" "$scratch/diagnostics" || { : >"$scratch/diagnostics"; fail "kcadm printed the secret"; }
left="$(files_since "$before")" || fail "the files in Keycloak's container cannot be listed"
[ -z "$left" ] || fail "kcadm left $left in Keycloak's container"
echo "kcadm read a person and wrote a group from stdin, and the container holds no new file"

# live_check.sh runs when sourced, so its function alone is taken from it.
eval "live_check_$(sed -n '/^set_enabled() {$/,/^}$/p' "$(dirname "${BASH_SOURCE[0]}")/../../scripts/live_check.sh")"
password_file="$scratch/password"
printf '%s' "$(openssl rand -hex 24)" >"$password_file"
create_person "$throwaway_person" '{"share_with_agents": ["yes"]}'
throwaway_id="$(person_id "$throwaway_person")"
admin PUT "$realm/users/$throwaway_id/groups/$(group_id_of "$group")" >/dev/null
# rest_of_the_person: what the admin API holds of the person beside the two fields the write sends.
rest_of_the_person() {
  admin GET "$realm/users/$throwaway_id" | jq --sort-keys 'del(.enabled, .requiredActions)'
  admin GET "$realm/users/$throwaway_id/groups" | jq --sort-keys .
  admin GET "$realm/users/$throwaway_id/credentials" | jq --sort-keys .
}
before_the_writes="$(rest_of_the_person)"
for part in '"share_with_agents"' '"kcadm-signs-in"' '"password"'; do
  grep -qF -- "$part" <<<"$before_the_writes" || fail "the throwaway person was made without $part"
done
for enabled in false true; do
  admin PUT "$realm/users/$throwaway_id" '{"requiredActions": ["UPDATE_PASSWORD"]}' >/dev/null
  person_id="$throwaway_id" live_check_set_enabled "$enabled"
  admin GET "$realm/users/$throwaway_id" |
    jq --exit-status --argjson enabled "$enabled" '.enabled == $enabled and .requiredActions == []' >/dev/null ||
    fail "the write with enabled=$enabled did not set it or left a required action"
  after="$(rest_of_the_person)"
  [ "$after" = "$before_the_writes" ] ||
    fail "the write with enabled=$enabled changed more: $(diff <(echo "$before_the_writes") <(echo "$after") || true)"
done
echo "the enable and disable writes change enabled and requiredActions alone and keep attributes, groups and the credential"

# From here the variable the secret comes from holds another value in the container.
wrong_secret=not-the-secret
eval "real_$(declare -f keycloak_exec)"
keycloak_exec() {
  local argument arguments=()
  for argument in "$@"; do
    arguments+=("$argument")
    [ "$argument" != -- ] || arguments+=(env "KC_BOOTSTRAP_ADMIN_CLIENT_SECRET=$wrong_secret")
  done
  real_keycloak_exec "${arguments[@]}"
}
# refused <command>...: the command fails, and what it prints holds neither secret, the sent one or the right one, nor the
# person's id; sets output.
refused() {
  local status=0
  output="$( ("$@") 2>&1)" || status=$?
  [ "$status" != 0 ] || fail "$1 worked with a wrong secret"
  ! grep -qF -- "$person_id" <<<"$output" || fail "$1 printed the person's id with a wrong secret"
  ! grep -qF -f "$admin_secret_file" -e "$wrong_secret" <<<"$output" || fail "$1 printed a secret"
  printf '%s\n' "${output//'::error::'/}"
}
refused kcadm get "users/$person_id/groups" --target-realm "$realm"
for first_call in "find_person $person" "find_group $group"; do
  read -r helper argument <<<"$first_call"
  refused "$helper" "$argument"
  grep -qF 'Keycloak cannot be signed in to or read' <<<"$output" ||
    fail "with a wrong secret $helper does not say that Keycloak cannot be signed in to or read"
done
echo "with a wrong secret kcadm ends non-zero, and a task's first call says that Keycloak cannot be signed in to or read"
