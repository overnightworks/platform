# shellcheck shell=bash
# Sourced by the scripts under tests/keycloak/ that call Keycloak's admin REST API and token endpoint from the runner,
# through a port-forward, which no NetworkPolicy sees. It needs namespace, REALM_FILE and RUNNER_TEMP; it sets realm,
# local_url and keycloak, and an EXIT trap that ends the forward; a script with its own trap calls stop_forward in it.
# The calls themselves are admin_requests.sh's.
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=../../scripts/loopback_forward.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/loopback_forward.sh"
# shellcheck source=admin_requests.sh
source "$(dirname "${BASH_SOURCE[0]}")/admin_requests.sh"

realm="$(yq '.realm' "$REALM_FILE")"
keycloak="$(kubectl -n "$namespace" get deployment keycloak -o json)"
keycloak_env() { NAME="$1" yq -p json '.spec.template.spec.containers[0].env[] | select(.name == strenv(NAME))' <<<"$keycloak"; }
read -r secret_name secret_key < <(keycloak_env KC_BOOTSTRAP_ADMIN_CLIENT_SECRET |
  yq '.valueFrom.secretKeyRef | .name + " " + .key')
read -r admin_client < <(keycloak_env KC_BOOTSTRAP_ADMIN_CLIENT_ID | yq '.value')
# The secret lives in a file so curl posts it from there, never from its command line.
admin_secret_file="$RUNNER_TEMP/keycloak-admin-secret"
trap 'stop_forward; rm -f -- "$admin_secret_file"' EXIT
(umask 077 && kubectl -n "$namespace" get secret "$secret_name" \
  -o go-template="{{index .data \"$secret_key\" | base64decode}}" >"$admin_secret_file")
mask_secret "$(<"$admin_secret_file")"

forward_log="$RUNNER_TEMP/keycloak-forward.log"
# Longer than any cell that uses it, so a run that no trap could end leaves no forward behind.
forward_limit=20m
start_forward "$namespace" keycloak 8080 "$forward_log" ||
  fail "the port-forward to Keycloak did not start: $(<"$forward_log")"
local_url="http://127.0.0.1:$forward_port"

# jwt_part <1|2> <token>: the decoded JSON of the token's header (1) or claims (2).
jwt_part() {
  cut -d . -f "$1" <<<"$2" | tr '_-' '/+' | awk '{ while (length($0) % 4) $0 = $0 "="; print }' | base64 --decode
}
# rerun_config_cli: deletes the finished Job and lets Flux run it again; returns once it completed.
rerun_config_cli() {
  kubectl -n "$namespace" delete job config-cli --wait --timeout=2m
  flux reconcile kustomization "$namespace" --timeout=10m
  kubectl -n "$namespace" wait job/config-cli --for=condition=Complete --timeout=10m
}
# client_secret_to_file <clientId> <file>: the client's secret as realm.yaml names it, read from the Secret keycloak under
# the key the Job config-cli took it from, straight into the file; masked in Actions' logs.
client_secret_to_file() {
  local secret_variable key
  secret_variable="$(CLIENT="$1" yq '.clients[] | select(.clientId == strenv(CLIENT)) | .secret' "$REALM_FILE" |
    sed 's/^$(env:\(.*\))$/\1/')"
  key="$(kubectl -n "$namespace" get job/config-cli -o json | NAME="$secret_variable" yq -p json \
    '.spec.template.spec.containers[0].env[] | select(.name == strenv(NAME)) | .valueFrom.secretKeyRef.key')"
  kubectl -n "$namespace" get secret keycloak -o go-template="{{index .data \"$key\" | base64decode}}" >"$2"
  mask_secret "$(<"$2")"
}
# sorted_list: the words of stdin, one per line, in byte order.
sorted_list() { tr ' ' '\n' | grep . | LC_ALL=C sort; }
# file_groups_of <username>: the groups REALM_FILE gives the user, sorted, one per line.
file_groups_of() { USER="$1" yq '.users[] | select(.username == strenv(USER)) | .groups[]' "$REALM_FILE" | sorted_list; }
# file_scope_audiences <scope>: the audiences REALM_FILE's mappers of the client scope add, sorted, one per line; a
# scope without such a mapper has none.
file_scope_audiences() {
  SCOPE="$1" yq '.clientScopes[] | select(.name == strenv(SCOPE)) | .protocolMappers[]
    | select(.protocolMapper == "oidc-audience-mapper") | .config."included.custom.audience" // .config."included.client.audience"' \
    "$REALM_FILE" | { sorted_list || true; }
}
# file_app_clients: the clients of the apps in REALM_FILE, sorted, one per line: a person signs in to them with the
# standard flow and they hold a secret.
file_app_clients() {
  yq '.clients[] | select(.standardFlowEnabled != false and .publicClient != true) | .clientId' "$REALM_FILE" | LC_ALL=C sort
}
# file_account_scopes: the client scopes to which REALM_FILE maps a role of the client account, one per line.
file_account_scopes() { yq '.clientScopeMappings.account[].clientScope' "$REALM_FILE"; }
