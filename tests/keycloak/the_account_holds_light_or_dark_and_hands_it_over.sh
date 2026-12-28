#!/usr/bin/env bash
# Spec: PD-19.
# the_account_holds_light_or_dark_and_hands_it_over.sh: a person's choice of light or dark in the realm of REALM_FILE, as
# config-cli applied it. Every app client's token for a person, from the code exchange and from the refresh grant,
# carries the right that writes the person's own account: the audience account and its role manage-account. Prints names
# and outcomes, never a token, a secret or a password; the throwaway person is deleted on every exit.
set -euo pipefail
umask 077
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
namespace="$KEYCLOAK_NAMESPACE"
# shellcheck source=admin_api.sh
source "$(dirname "${BASH_SOURCE[0]}")/admin_api.sh"

person=theme-person
scratch="$(mktemp -d "$RUNNER_TEMP/theme-cells.XXXXXX")"
password_file="$scratch/password"
# shellcheck source=sign_in.sh
source "$(dirname "${BASH_SOURCE[0]}")/sign_in.sh"
remove_throwaways() {
  local id
  id="$(admin GET "$realm/users?exact=true&username=$person" | jq --raw-output '.[0].id // empty')" || id=""
  [ -z "$id" ] || admin DELETE "$realm/users/$id" || echo "::warning::the throwaway user $person was not deleted"
  rm -rf -- "$scratch" "$admin_secret_file"
  kill "$forward_pid" 2>/dev/null || true
}
trap remove_throwaways EXIT
trap 'exit 143' TERM INT

# The clients of the apps: a person signs in to them with the standard flow and they hold a secret.
mapfile -t app_clients < <(yq '.clients[] | select(.standardFlowEnabled != false and .publicClient != true) | .clientId' "$REALM_FILE")
[ "${#app_clients[@]}" -gt 0 ] || fail "$REALM_FILE declares no app client"
openssl rand -hex 24 | tr -d '\n' >"$password_file"
mask_secret "$(<"$password_file")"
create_person "$person" '{}'

lacking=()
# check_right <grant>: the access token of the last answer names account as an audience and holds its role manage-account.
check_right() {
  local lacks
  lacks="$(claims_of "$(jq --raw-output .access_token "$response_file")" | jq --raw-output '[
      (select([.aud] | flatten | index("account") == null) | "the audience account"),
      (select(.resource_access.account.roles // [] | index("manage-account") == null) | "the role manage-account")]
    | join(" and ")')"
  if [ -n "$lacks" ]; then
    lacking+=("$client ($1) lacks $lacks")
    echo "M5: the access token of $client ($1) lacks $lacks"
  else
    echo "M5: the access token of $client ($1) holds the audience account and the role manage-account"
  fi
}
for client_id in "${app_clients[@]}"; do
  use_client "$client_id"
  sign_in
  exchange_code
  check_right "code exchange"
  refresh_grant
  check_right "refresh grant"
done
[ "${#lacking[@]}" = 0 ] || fail "M5: an app's token cannot write the person's account: ${lacking[*]}"
