#!/usr/bin/env bash
# The unit board-messenger as mise writes it from mise.toml: it runs the release Board's Component names, its settings are
# the ones their owners declare, its PATH finds what the messenger starts, and it names the secret's file and never the
# secret. systemctl is a fake, so nothing starts.
# Usage: tests/bootstrap/board_messengers_unit_follows_boards_release_and_its_owners_settings.sh
set -euo pipefail
# shellcheck source=messenger_support.sh
source "$(dirname "${BASH_SOURCE[0]}")/messenger_support.sh"

assert_the_unit_runs_the_components_release() {
  local release exec_start
  release="$(component_release)"
  [ -f "$unit_file" ] || fail "the units part wrote no $unit_file: $(cat "$world/apply.log")"
  exec_start="$(unit_exec_start)"
  [[ $exec_start == */"$release"/* ]] || fail "the unit runs '$exec_start', which is not of the Component's release $release"
  [ "$(unit_variable SERVICE_VERSION)" = "$release" ] ||
    fail "SERVICE_VERSION is '$(unit_variable SERVICE_VERSION)', not the Component's release $release"
}

# board_setting <name>: the value Board's Deployment sets for the variable.
board_setting() {
  setting="$1" in_world mise exec -- yq \
    'select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.name == strenv(setting)) | .value' \
    "$repository_root/apps/board/board.yaml"
}

# assert_setting <variable> <value its owner declares>
assert_setting() {
  [ "$(unit_variable "$1")" = "$2" ] || fail "$1 is '$(unit_variable "$1")', not '$2' as its owner declares"
}

new_world release
apply_units
assert_the_unit_runs_the_components_release
first_release="$(component_release)"

mutant "$repository_root/$component" "$world/repository/$component" 's/newTag: .*/newTag: 2000.1.2/'
apply_units
assert_the_unit_runs_the_components_release

assert_setting BOARD_MESSENGER_ORIGIN "$(board_setting BOARD_PUBLIC_ORIGIN)"
assert_setting BOARD_MESSENGER_TOKEN_ENDPOINT "$(board_setting BOARD_OIDC_ISSUER)/protocol/openid-connect/token"
assert_setting BOARD_MESSENGER_SCOPE "$(board_setting REALM_MCP_SCOPE)"
client="$(unit_variable BOARD_MESSENGER_CLIENT_ID)"
CLIENT="$client" SCOPE="$(unit_variable BOARD_MESSENGER_SCOPE)" in_world mise exec -- yq --exit-status \
  '.clients[] | select(.clientId == strenv(CLIENT) and .serviceAccountsEnabled == true
    and (((.defaultClientScopes // []) + (.optionalClientScopes // [])) | any_c(. == strenv(SCOPE))))' \
  "$repository_root/infrastructure/keycloak/realm.yaml" >/dev/null 2>&1 ||
  fail "'$client' is no service-account client of realm.yaml that lists the unit's scope"

# The messenger starts `aco mcp` with the unit's environment, and aco reads the forge with git and gh. So PATH holds uv's
# tool directory of the login, where aco lies, and the system's directory of git and of gh beside it, which the bare
# image of CI does not install.
search_path="$(unit_variable PATH)"
search_path="${search_path//%h/$world/home}"
tool_directory="$(in_world mise exec -- uv tool dir --bin)"
[[ :$search_path: == *":$tool_directory:"* ]] ||
  fail "PATH is '$search_path', without uv's tool directory $tool_directory, where aco lies"
env -i "PATH=$search_path" /bin/sh -c 'command -v git' >/dev/null || fail "PATH is '$search_path', which finds no git"

# A variable named like a secret names a file, never a value; a failure prints the name only, as the value may be one.
mapfile -t secret_variables < <(unit_variables | grep -E '^[A-Z_]*((SECRET|PASSWORD|CREDENTIAL)[A-Z_]*|(TOKEN|KEY)(_FILE)?)=')
[ "${#secret_variables[@]}" -gt 0 ] || fail "the unit names no secret's file"
for variable in "${secret_variables[@]}"; do
  [[ ${variable%%=*} == *_FILE && ${variable#*=} == %h/* ]] ||
    fail "${variable%%=*} is named like a secret and is no file below %h"
done

# The mutant of the first row: with no release to read, mise skips the unit. The other units show that the part ran.
new_world release_without_a_tag
mutant "$repository_root/$component" "$world/repository/$component" '/newTag:/d'
apply_units
compgen -G "${unit_file%/*}/dev.mise.*.service" >/dev/null || fail "the units part wrote no unit at all: $(cat "$world/apply.log")"
[ ! -e "$unit_file" ] || fail "a Component without newTag still gives a messenger unit"

echo "the unit runs the Component's release $first_release and follows it to a moved one, takes its settings from their owners, finds what the messenger starts and names only the secret's file; a Component without newTag gives no unit"
