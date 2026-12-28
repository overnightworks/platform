#!/usr/bin/env bash
# Spec: PD-17: people-sharing serves the ids of the people at yes and of the members of /agents to board's pods, at the
# address board's Deployment names, and to no other; its client holds view-users as its one admin role, and its token
# reads users and groups and is refused a write, the clients and the events; the list rests in memory; its pod sends only
# to cluster DNS and Keycloak; its log holds no id, username or e-mail; a person's own account neither lists nor writes
# the choice; before its first read the route answers 503; a switch to no leaves the served list within two lists.
# keycloak:share-with-agents sets one person's choice to yes and to no, changes nothing else of the account, also of one
# that is switched off, and prints no id.
set -euo pipefail
umask 077
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
namespace="$KEYCLOAK_NAMESPACE"
# shellcheck source=../client_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../client_pod.sh"
# shellcheck source=../network/applied_app_pod.sh
source "$(dirname "${BASH_SOURCE[0]}")/../network/applied_app_pod.sh"
applied_revision="$(kubectl --namespace flux-system get kustomization people-sharing -o jsonpath='{.status.lastAppliedRevision}')"
[ "${applied_revision##*@sha1:}" = "$CANDIDATE_REVISION" ] ||
  fail "the Kustomization people-sharing applied '$applied_revision', not the candidate $CANDIDATE_REVISION"
kubectl --namespace "$namespace" wait deployment/people-sharing --for=condition=Available --timeout=5m
# shellcheck source=../keycloak/admin_api.sh
source "$(dirname "${BASH_SOURCE[0]}")/../keycloak/admin_api.sh"

attribute=share_with_agents
yes_first=sharing-yes-first
yes_second=sharing-yes-second
at_no=sharing-no
people=("$yes_first" "$yes_second" "$at_no")
password_client=sharing-password-grant
before_first_read="people-sharing-before-the-first-read"
scratch="$(mktemp -d "$RUNNER_TEMP/people-sharing-cells.XXXXXX")"
password_file="$scratch/password"
secret_file="$scratch/client-secret"
answer="$scratch/answer"

remove_throwaways() {
  local cell_status=$? username id uuid
  delete_object --namespace "$namespace" delete pod "$before_first_read" people-sharing-egress-probe free-egress-probe \
    --ignore-not-found --wait --timeout=2m
  delete_object --namespace "$BOARD_NAMESPACE" delete pod sharing-reader sharing-no-reader --ignore-not-found --wait --timeout=2m
  for username in "${people[@]}"; do
    id="$(person_id "$username")" || id=""
    [ -z "$id" ] || [ "$id" = null ] || admin DELETE "$realm/users/$id" ||
      echo "::warning::the throwaway user $username was not deleted"
  done
  uuid="$(admin GET "$realm/clients?clientId=$password_client" | jq --raw-output '.[0].id // empty')" || uuid=""
  [ -z "$uuid" ] || admin DELETE "$realm/clients/$uuid" || echo "::warning::the throwaway client was not deleted"
  rm -rf -- "$scratch" "$admin_secret_file"
  kill "$forward_pid" 2>/dev/null || true
  end_deletions "$cell_status"
}
trap remove_throwaways EXIT
trap 'exit 143' TERM INT

openssl rand -hex 24 | tr -d '\n' >"$password_file"
mask_secret "$(<"$password_file")"
create_person "$yes_first" "{\"$attribute\": [\"yes\"]}"
create_person "$yes_second" '{"agent_owner": ["sharing-probe-owner"]}'
create_person "$at_no" "{\"$attribute\": [\"no\"]}"
yes_first_id="$(person_id "$yes_first")"
yes_second_id="$(person_id "$yes_second")"
at_no_id="$(person_id "$at_no")"
both_yes="$(jq --null-input --compact-output --arg first "$yes_first_id" --arg second "$yes_second_id" '[$first, $second] | sort')"
admin PUT "$realm/users/$yes_second_id" '{"requiredActions": ["UPDATE_PASSWORD"]}' >/dev/null
# account_but_choice: yes_second's account without the choice, the order of keys and lists and empty attributes aside.
account_but_choice() {
  admin GET "$realm/users/$yes_second_id" | jq --sort-keys --arg attribute "$attribute" \
    '.attributes //= {} | del(.attributes[$attribute]) | walk(if type == "array" then sort else . end)'
}
# share_yes_second <yes|no>: keycloak:share-with-agents sets her choice, changes nothing else and prints no id.
share_yes_second() {
  local before after output="$scratch/share-$1"
  before="$(account_but_choice)"
  mise run keycloak:share-with-agents "$yes_second" "$1" >"$output" 2>&1 ||
    fail "keycloak:share-with-agents $yes_second $1 failed: $(<"$output")"
  ! grep -qF -- "$yes_second_id" "$output" || fail "keycloak:share-with-agents prints the person's id"
  after="$(account_but_choice)"
  [ "$after" = "$before" ] || fail "keycloak:share-with-agents $1 changed more than $attribute"
  [ "$(admin GET "$realm/users/$yes_second_id" | jq --compact-output --arg attribute "$attribute" \
    '.attributes[$attribute]')" = "[\"$1\"]" ] || fail "keycloak:share-with-agents did not set $attribute to $1"
  echo "keycloak:share-with-agents sets $yes_second to $1 and changes nothing else"
}
account_but_choice | jq --exit-status '.enabled and .requiredActions == ["UPDATE_PASSWORD"]
  and .attributes.agent_owner == ["sharing-probe-owner"]' >/dev/null ||
  fail "$yes_second lacks the required action or agent_owner, so keeping them proves nothing"
share_yes_second yes

# served: the list as nginx serves it, asked in its own container.
served() { kubectl --namespace "$namespace" exec deployment/people-sharing -c nginx -- wget -q -O - http://127.0.0.1:8080/sharing.json; }
holds_both_yes() {
  served 2>/dev/null | jq --exit-status --argjson both "$both_yes" '$both - .agents == []' >/dev/null
}
until_true 60 "the served list holds both people at yes" holds_both_yes

public_url="$(keycloak_env KC_HOSTNAME | yq '.value')"
agent_accounts="$(admin GET "$realm/groups/$(group_id_of /agents)/members?max=1000" | jq --compact-output '[.[].id] | sort')"
[ "$(jq length <<<"$agent_accounts")" -gt 0 ] || fail "/agents holds no account, so the check of agent_accounts proves nothing"
list="$(served)"
jq --exit-status --arg issuer "$public_url/realms/$realm" --arg at_no "$at_no_id" --argjson agent_accounts "$agent_accounts" '
  .version == 1 and .issuer == $issuer and (.agent_accounts | sort) == $agent_accounts and .public == []
  and (.agents | index($at_no) == null) and (.valid_until | fromdate) > now and (.valid_until | fromdate) <= now + 60' \
  >/dev/null <<<"$list" || fail "the served list is not version 1 of the issuer with the members of /agents, an empty public, no person at no and a valid_until within 60 seconds"
echo "the served list names the realm's issuer, the $(jq length <<<"$agent_accounts") members of /agents, an empty public and both people at yes"

# Before the first read: nginx alone, as the Deployment runs it, over a volume no poll writes.
kubectl --namespace "$namespace" get deployment people-sharing -o json | jq --arg name "$before_first_read" '
  .spec.template.spec | {apiVersion: "v1", kind: "Pod", metadata: {name: $name},
    spec: ([.containers[] | select(.name == "nginx")] as $nginx
      | {automountServiceAccountToken, enableServiceLinks, securityContext, containers: $nginx,
         volumes: [.volumes[] | select(.name as $volume | [$nginx[].volumeMounts[].name] | index($volume))]})}' |
  kubectl --namespace "$namespace" create -f -
# Ready means its readiness, the fixed path, answers with no list.
kubectl --namespace "$namespace" wait "pod/$before_first_read" --for=condition=Ready --timeout=3m
before="$(kubectl --namespace "$namespace" exec "$before_first_read" -- wget -S -O /dev/null http://127.0.0.1:8080/sharing.json 2>&1)" &&
  fail "nginx served a list before the first read"
grep -qF 'HTTP/1.1 503' <<<"$before" || fail "before the first read the route answered not 503: $before"
echo "before the first read the Pod is Ready and the list answers 503"

# Who reads: a Pod with board's labels, which board's egress and people-sharing's ingress admit, and no other Pod.
applied_app_pod "$BOARD_NAMESPACE"
board_labels="$(jq --compact-output '.items[0].metadata.labels | del(.["pod-template-hash"])' <<<"$pod_json")"
url="$(kubectl --namespace "$BOARD_NAMESPACE" get deployment board -o json | jq --raw-output '.spec.template.spec.containers[]
  | select(.name == "board") | .env[] | select(.name == "BOARD_SHARING_LIST_URL") | .value')"
[ -n "$url" ] || fail "board's container carries no BOARD_SHARING_LIST_URL"
client_labels="$board_labels" request_body "$BOARD_NAMESPACE" sharing-reader people-sharing "$url"
[ "$exit_code" = 0 ] && jq --exit-status --argjson both "$both_yes" '$both - .agents == []' >/dev/null <<<"$status" ||
  fail "a Pod with board's labels $board_labels did not get the list: curl exited $exit_code"
echo "a Pod with board's labels gets the list"
request "$BOARD_NAMESPACE" sharing-no-reader people-sharing "$url"
[ "$status" = 000 ] && { [ "$exit_code" = 7 ] || [ "$exit_code" = 28 ]; } ||
  fail "a Pod of board's namespace without its labels got '$status', curl exit $exit_code"
echo "a Pod of board's namespace without board's labels is refused"

# The job's egress: Keycloak, and neither Postgres beside it nor an address outside the cluster.
job_labels="$(kubectl --namespace "$namespace" get deployment people-sharing -o json | jq --compact-output .spec.template.metadata.labels)"
open_target="keycloak.$namespace.svc.cluster.local:8080"
closed_targets=("postgres.$namespace.svc.cluster.local:5432" "$OUTSIDE_TARGET")
egress_probe "$namespace" people-sharing-egress-probe "$job_labels" "$open_target" "${closed_targets[@]/#/!}"
[ "$probe_log" = "$(printf '%s open\n' "$open_target" && printf '%s closed\n' "${closed_targets[@]}")" ] ||
  fail "a Pod with people-sharing's labels does not reach exactly $open_target"
egress_probe "$namespace" free-egress-probe '{}' "$open_target" "${closed_targets[@]}"
[ "$probe_log" = "$(printf '%s open\n' "$open_target" "${closed_targets[@]}")" ] ||
  fail "a Pod without people-sharing's labels does not reach every target, so the probe proves no policy"
echo "the job's Pod reaches $open_target and neither ${closed_targets[*]}"

# The job's own token: the reads of users it makes, and a refusal of a write and of a read outside users and groups.
client_secret_to_file people-sharing "$secret_file"
job_token="$(curl --silent --show-error --fail --data grant_type=client_credentials --data client_id=people-sharing \
  --data-urlencode "client_secret@$secret_file" "$local_url/realms/$realm/protocol/openid-connect/token" | jq --raw-output .access_token)"
mask_secret "$job_token"
# job_status <curl argument>...: the status of a request with the job's token; the body goes to the answer file.
job_status() { bearer_curl "$job_token" --silent --output "$answer" --write-out '%{http_code}' "$@"; }
admin_url="$local_url/admin/realms/$realm"
[ "$(job_status "$admin_url/users?q=$attribute:yes")" = 200 ] || fail "the job's token cannot list the people at yes"
[ "$(jq --compact-output '[.[].id] | sort' "$answer")" = "$both_yes" ] ||
  fail "the filtered listing holds not exactly the two people at yes"
[ "$(job_status "$admin_url/users/count?q=$attribute:yes")" = 200 ] && [ "$(<"$answer")" = 2 ] ||
  fail "the filtered count is not the two people at yes"
echo "the filtered listing and its count hold exactly the two people at yes"
written="$(job_status --request PUT --header 'Content-Type: application/json' --data '{"firstName": "Written"}' "$admin_url/users/$at_no_id")"
clients="$(job_status "$admin_url/clients")"
events="$(job_status "$admin_url/events")"
[ "$written $clients $events" = "403 403 403" ] ||
  fail "the job's token got $written at PUT users, $clients at GET clients and $events at GET events, not 403 each"
[ "$(admin GET "$realm/users/$at_no_id" | jq --raw-output .firstName)" = Probe ] || fail "the refused write changed the person"
[ "$(admin GET "$realm" | jq --raw-output .scimApiEnabled)" = false ] || fail "the realm serves the SCIM interface"
echo "the job's token is refused a write, the clients and the events, and the realm serves no SCIM"

# One admin role: Keycloak decides an admin right from the service account's own roles, those of its groups and composite
# roles included, whatever the token carries, so the effective roles are read; view-users holds the two query roles.
client_uuid="$(admin GET "$realm/clients?clientId=people-sharing" | jq --exit-status --raw-output '.[0].id')"
management_uuid="$(admin GET "$realm/clients?clientId=realm-management" | jq --exit-status --raw-output '.[0].id')"
service_account_id="$(admin GET "$realm/clients/$client_uuid/service-account-user" | jq --exit-status --raw-output .id)"
held="$(admin GET "$realm/users/$service_account_id/role-mappings/clients/$management_uuid/composite" |
  jq --raw-output '[.[].name] | sort | join(" ")')"
[ "$held" = "query-groups query-users view-users" ] ||
  fail "the service account of people-sharing holds realm-management's '$held', not view-users alone"
scoped="$(admin GET "$realm/clients/$client_uuid/scope-mappings" | jq --compact-output '[(.realmMappings // [])[].name,
  ((.clientMappings // {})[] | .client as $client | .mappings[] | "\($client)/\(.name)")]')"
[ "$scoped" = '["realm-management/view-users"]' ] ||
  fail "the scope mappings of the client people-sharing are $scoped, not realm-management's view-users alone"
# The list's mount in the nginx container is the volume the poll writes; a tmpfs is memory.
list_filesystem="$(kubectl --namespace "$namespace" exec deployment/people-sharing -c nginx -- cat /proc/mounts |
  awk '$2 == "/srv/list" {print $3}')"
[ "$list_filesystem" = tmpfs ] || fail "the list rests on '$list_filesystem', not on a tmpfs in memory"
echo "people-sharing holds view-users as its one admin role, and its list rests in memory"

# A person's own account neither lists nor writes the choice, and a write of another field keeps it.
create_password_client "$password_client"
own_token="$(person_token "$password_client" "$at_no")"
choice() { admin GET "$realm/users/$at_no_id" | jq --raw-output --arg attribute "$attribute" '.attributes[$attribute] // [] | join(",")'; }
refused="$(account_write "$own_token" "$at_no" Probe "{\"$attribute\": [\"yes\"]}" "$answer")"
[ "$refused" = 400 ] && [ "$(jq --raw-output .errorMessage "$answer")" = error-user-attribute-read-only ] ||
  fail "a person writing $attribute got $refused, not 400 error-user-attribute-read-only"
renamed="$(account_write "$own_token" "$at_no" Renamed '{}' "$answer")"
[ "$renamed" = 204 ] || fail "a person changing only the first name got $renamed, not 204"
[ "$(choice)" = no ] || fail "a person's own writes changed $attribute to '$(choice)'"
account_of "$own_token" | jq --exit-status --arg attribute "$attribute" '([.userProfileMetadata.attributes[].name]
  | (index("email") != null and index($attribute) == null)) and (.attributes[$attribute] == null)' >/dev/null ||
  fail "a person's account lists $attribute or no attribute at all"
echo "a person's own account refuses a write of $attribute, keeps it over a write of another field and lists it nowhere"

# A switch to no: at most two lists after it still hold the person, each told apart by its valid_until.
put_changed "$realm/users/$yes_first_id" '.attributes[$attribute] = ["no"]' --arg attribute "$attribute"
holding=""
deadline=$((SECONDS + 60))
while true; do
  list="$(served)" || fail "the list is not served after the switch"
  jq --exit-status --arg id "$yes_first_id" '.agents | index($id) != null' >/dev/null <<<"$list" || break
  holding+="$(jq --raw-output .valid_until <<<"$list")"$'\n'
  [ "$SECONDS" -lt "$deadline" ] || fail "the switch to no did not reach the served list within 60 seconds"
  sleep 1
done
lists_holding="$(sort -u <<<"$holding" | sed '/^$/d' | wc -l)"
[ "$lists_holding" -le 2 ] || fail "$lists_holding lists after the switch to no still held the person, not at most two"
jq --exit-status --arg id "$yes_second_id" '.agents | index($id) != null' >/dev/null <<<"$list" ||
  fail "the list after the switch lost the other person at yes"
echo "after the switch to no $lists_holding lists still held the person, and the next one does not"

set_enabled "$realm/users/$yes_second_id" false
account_but_choice | jq --exit-status '(.enabled | not) and .requiredActions == ["UPDATE_PASSWORD"]' >/dev/null ||
  fail "$yes_second is not switched off with an open required action"
share_yes_second no
lacks_yes_second() {
  served 2>/dev/null | jq --exit-status --arg id "$yes_second_id" '.agents | index($id) == null' >/dev/null
}
until_true 60 "the served list loses the person keycloak:share-with-agents set to no" lacks_yes_second
echo "the served list loses the switched-off person the task set to no"

job_log="$(kubectl --namespace "$namespace" logs deployment/people-sharing -c poll)"
grep -qF "accounts at yes" <<<"$job_log" || fail "the job's log holds no count of a read"
for username in "${people[@]}"; do
  for value in "$username" "$username@example.invalid"; do
    ! grep -qF -- "$value" <<<"$job_log" || fail "the job's log holds a username or an e-mail"
  done
done
for id in "$yes_first_id" "$yes_second_id" "$at_no_id" $(jq --raw-output '.[]' <<<"$agent_accounts"); do
  ! grep -qF -- "$id" <<<"$job_log" || fail "the job's log holds an account's id"
done
echo "the job's log holds counts and no id, username or e-mail of the people and agents"
