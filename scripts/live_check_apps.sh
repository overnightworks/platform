# shellcheck shell=bash
# Sourced by live_check.sh and live_check_report.sh: the one table of the apps the sign-in check covers.
# The apps this command signs in to, one row each, and the one list of their names (the usage message and the cleanup
# read it): the app, which is also its client in realm.yaml, whose redirect URIs are its hosts (the one at the origin of its
# baseUrl is its first host, each with its own redirect URI as callback); the namespace and name of the Deployment that must
# be Available; and the paths of the app's own routes (its route contract): where a sign-in starts at every host, and, at
# the first host only, the account route that answers 200 signed in and 401 otherwise, and the sign-out.
app_table='
hopin        hopin        hopin   /auth/start  /api/account  /logout
skat         skat         skat    /auth/start  /api/account  /logout
board        board        board   /auth/start  /api/account  /logout
presentator  presentator  web     /login/oidc  /api/account  /logout
songmaker    songmaker    web     /login/oidc  /api/auth/me  /auth/logout
'
# The hosts of a client other than the one of its baseUrl, which have no account route or sign-out: the app, the host's first
# DNS label, its session check, the Accept header the check needs and the code it answers a session its gate accepted. The
# check answers 401 signed out. A client's hosts in realm.yaml and its rows here must name the same hosts.
second_host_table='
presentator  presentator-talk  /copresenter/who  application/json  404
'
app_names() { awk 'NF { print $1 }' <<<"$app_table"; }
app_row() { awk -v wanted="$1" '$1 == wanted' <<<"$app_table"; }
# app_repository <app>: the GitHub repository of the app, which the report opens its items at and the journeys tier's
# checkout must name as its origin.
app_repository() { printf 'overnightworks/%s' "$1"; }
# second_host_labels <app>: the first DNS labels of the app's rows in second_host_table, one per line.
second_host_labels() { awk -v wanted="$1" '$1 == wanted { print $2 }' <<<"$second_host_table"; }
# second_host_row <app> <label>: the row of that host.
second_host_row() { awk -v wanted="$1" -v label="$2" '$1 == wanted && $2 == label' <<<"$second_host_table"; }
