# shellcheck shell=bash
# Sourced by live_check.sh and live_check_report.sh: the one table of the apps the sign-in check covers.
# The apps this command signs in to, one row each, and the one list of their names (the usage message and the cleanup
# read it): the app, which is also its client in realm.yaml, whose redirect URIs are its hosts (the one at the origin of its
# baseUrl is its first host, each with its own redirect URI as callback), and the namespace and name of the Deployment that
# must be Available.
app_table='
hopin        hopin        hopin
skat         skat         skat
board        board        board
presentator  presentator  web
songmaker    songmaker    web
'
app_names() { awk 'NF { print $1 }' <<<"$app_table"; }
app_row() { awk -v wanted="$1" '$1 == wanted' <<<"$app_table"; }
# app_repository <app>: the GitHub repository of the app, which the report opens its items at and the journeys tier's
# checkout must name as its origin.
app_repository() { printf 'overnightworks/%s' "$1"; }
