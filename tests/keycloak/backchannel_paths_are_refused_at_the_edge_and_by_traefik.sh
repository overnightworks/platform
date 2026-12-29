#!/usr/bin/env bash
# The path of every backchannel.logout.url that realm.yaml declares is one the public cannot reach at any host of its
# client: each host of the client's redirect URIs lists it under denied_paths in src/opentofu/cloudflare/zone.yaml, and
# the rule of Traefik's router backchannel-logout-refused in infrastructure/traefik/values.yaml matches it. The paths are
# read from those files alone. It then judges changed inputs and fails unless each is named. Exits 1 on the first breach.
# Usage: mise exec -- tests/keycloak/backchannel_paths_are_refused_at_the_edge_and_by_traefik.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
realm_file="$repository_root/infrastructure/keycloak/realm.yaml"
zone_file="$repository_root/src/opentofu/cloudflare/zone.yaml"
traefik_values="$repository_root/infrastructure/traefik/values.yaml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# judge <realm file> <zone file> <Traefik values>: a `problem:` line for each breach.
judge() {
  local rule pattern client url redirect_uris uri host path denied judged=0
  rule="$(yq '.providers.file.content.http.routers."backchannel-logout-refused".rule // ""' "$3")"
  [[ "$rule" =~ ^PathRegexp\(\`(.*)\`\)$ ]] || {
    echo "problem: Traefik's router backchannel-logout-refused has no rule that is one PathRegexp"
    return 0
  }
  pattern="${BASH_REMATCH[1]}"
  while read -r client url redirect_uris; do
    judged=$((judged + 1))
    path="/${url#*://*/}"
    grep -qP -- "$pattern" <<<"$path" || echo "problem: $client: Traefik's rule does not refuse $path"
    for uri in $redirect_uris; do
      host="${uri#*://}"
      host="${host%%/*}"
      denied="$(HOST="$host" yq '.hosts[strenv(HOST)].denied_paths // [] | .[]' "$2")"
      grep -qxF -- "$path" <<<"$denied" || echo "problem: $client: the edge does not refuse $path at $host"
    done
  done < <(yq '.clients[] | select(.attributes["backchannel.logout.url"])
    | .clientId + " " + .attributes["backchannel.logout.url"] + " " + (.redirectUris | join(" "))' "$1")
  [ "$judged" -gt 0 ] || echo "problem: no client declares a backchannel.logout.url, so nothing was judged"
}

problems="$(judge "$realm_file" "$zone_file" "$traefik_values")"
[ -z "$problems" ] || {
  echo "$problems"
  fail "a back-channel logout path is reachable from outside"
}

client_entry='.clients[] | select(.clientId == strenv(CLIENT))'
CLIENT="$(yq '[.clients[] | select(.attributes["backchannel.logout.url"])] | .[0].clientId' "$realm_file")"
export CLIENT
HOST="$(yq "$client_entry | .redirectUris[0]" "$realm_file")"
HOST="${HOST#*://}"
export HOST="${HOST%%/*}"
# mutant_of <file> <yq expression> <name>: a copy of the file changed by the expression, at $work/<name>.
mutant_of() {
  yq "$2" "$1" >"$work/$3"
  ! cmp -s <(yq '.' "$1") "$work/$3" || fail "the mutant $2 changes nothing"
}

mutant_of "$realm_file" "($client_entry | .attributes[\"backchannel.logout.url\"]) += \"-moved\"" realm.yaml
expect_problem "$CLIENT: the edge does not refuse" "a back-channel URL at another path than the edge's" \
  judge "$work/realm.yaml" "$zone_file" "$traefik_values"
mutant_of "$zone_file" '.hosts[strenv(HOST)].denied_paths = []' zone.yaml
expect_problem "at $HOST" "a host of the client that denies nothing" judge "$realm_file" "$work/zone.yaml" "$traefik_values"
mutant_of "$realm_file" "($client_entry | .redirectUris) += [\"https://unlisted.example.invalid/\"]" realm.yaml
expect_problem "at unlisted.example.invalid" "a further host of the client that the zone does not list" \
  judge "$work/realm.yaml" "$zone_file" "$traefik_values"
mutant_of "$traefik_values" '.providers.file.content.http.routers."backchannel-logout-refused".rule = "PathRegexp(`^$`)"' values.yaml
expect_problem "Traefik's rule does not refuse" "a Traefik rule that matches no path" judge "$realm_file" "$zone_file" "$work/values.yaml"
echo "every back-channel logout path is refused at the edge at each host of its client and by Traefik's rule, and every mutant is red"
