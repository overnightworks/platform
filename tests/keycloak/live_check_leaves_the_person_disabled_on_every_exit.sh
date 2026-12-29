#!/usr/bin/env bash
# Spec: OPS-18, OPS-19, OPS-20, OPS-21, OPS-66, OPS-67, OPS-68, OPS-69, OPS-70, OPS-71, OPS-72, OPS-73, OPS-75, OPS-76, OPS-77, OPS-78, OPS-79, OPS-80, OPS-81, OPS-82, OPS-83, OPS-84, OPS-85, OPS-86, OPS-114, OPS-115, OPS-116, OPS-117, OPS-118, OPS-119, OPS-120.
# Drive `mise run live:check <app>` against a fake kubectl, whose kcadm answers from a small model of the realm's test
# person, and a fake curl, which models each app's sign-in routes and Keycloak's login form, for what the live stack
# cannot arrange: that the per-run password stands in no argument, no output, no child's environment and no file of the
# run's runtime and temporary directories, and reaches kcadm and curl on stdin only; that no cookie or code is printed;
# that the enable write clears the required actions and the brute-force clear comes before the sign-in; that for each app
# a success and a red sign-in, and for hopin a failed write, each end with the person signed
# out, its credentials deleted and the person disabled, read back; that a first read of the person that fails writes
# nothing, and a read-back after the disable that fails is named with the person disabled all the same;
# that a failing sign-out or credential delete does not stop the steps after it and is named; that an undeclared
# person, live groups that differ from the file, a missing or unknown app, a held lock and a Deployment that is not
# Available are refused or skipped with no write; that a client whose redirect URIs are unusable is refused before any
# call; that every other answer of the session route than 204 signed in and 401 signed out is red at its step; that an app
# with a second host signs in at both, by its redirect URI alone; that the public back-channel route must be
# refused by Cloudflare's block and a realm logout must end a second sign-in's session, each red naming its step otherwise;
# and that what an untrapped earlier run left, a jar of any app included, is cleaned up first.
# Usage: mise exec -- tests/keycloak/live_check_leaves_the_person_disabled_on_every_exit.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=live_check_fakes.sh
source "$repository_root/tests/keycloak/live_check_fakes.sh"


# ----------------------------------------------------------------------------------- a success and a refusal per app
for contract in "${contracts[@]}"; do
  checked_app="${contract%% *}"

  prepare_case "success-$checked_app"
  run_command "success-$checked_app"
  expect_result "success-$checked_app" 0 green
  kept_secret "success-$checked_app"
  left_clean "success-$checked_app"
  [ "$(<"$state/enable-required-actions")" = '[]' ] || refuse "success-$checked_app: the enable write left required actions"
  [ -e "$state/password-on-kcadm-stdin" ] && [ -e "$state/password-on-curl-stdin" ] ||
    refuse "success-$checked_app: the password did not reach kcadm and the form on stdin"
  in_order "success-$checked_app" 'brute-force-cleared' 'write enabled=true' 'password-set' 'curl: start' 'curl: login page' \
    'curl: sign-in form' 'curl: callback' 'curl: account'
  cleanup_order "success-$checked_app"
  grep -q 'account=204 .*sign-out=200 account-after=401' "$output_file" ||
    refuse "success-$checked_app: the output holds not the codes of the sign-in and sign-out"
  echo "$checked_app: a success signs in on stdin credentials only, clears the required actions, and leaves the person signed out, disabled, with no credential and no file"

  prepare_case "red-sign-in-$checked_app"
  run_command "red-sign-in-$checked_app" FAKE_SIGNIN=refused
  expect_result "red-sign-in-$checked_app" 1 red
  kept_secret "red-sign-in-$checked_app"
  left_clean "red-sign-in-$checked_app"
  cleanup_order "red-sign-in-$checked_app"
  grep -qE "^live:check: $checked_app red .* step=sign-in-form\$" "$output_file" || refuse "red-sign-in-$checked_app: the result line names not the failed step"
  echo "$checked_app: a refused sign-in is red, and the person is signed out and disabled"
done
checked_app=hopin

# An app with one host prints its result line as it always did; one with two signs in at both and reads the second back
# after Keycloak's logout.
prepare_case one-host-line
run_command one-host-line
grep -qxF 'live:check: hopin green (start=303 login-page=200 sign-in-form=302 callback=303 account=204 backchannel-refusal=403 sign-out=200 account-after=401 again-start=303 again-login-page=200 again-sign-in-form=302 again-callback=303 again-account=204 realm-logout=ended account-after-realm-logout=401)' "$output_file" ||
  refuse "one-host-line: the result line changed"
no_event 'second-host' || refuse "one-host-line: a second host was reached"
echo "hopin: an app with one host prints its result line with the back-channel codes and reaches no second host"

checked_app=presentator
prepare_case two-hosts-line
run_command two-hosts-line
grep -qxF 'live:check: presentator green (start=303 login-page=200 sign-in-form=302 callback=303 account=204 presentator-talk-start=303 presentator-talk-sso=302 presentator-talk-callback=303 presentator-talk-account=204 backchannel-refusal=403 sign-out=200 account-after=401 again-start=303 again-login-page=200 again-sign-in-form=302 again-callback=303 again-account=204 realm-logout=ended account-after-realm-logout=401 presentator-talk-account-after=401)' "$output_file" ||
  refuse "two-hosts-line: the result line holds not both hosts' codes"
kept_secret two-hosts-line
left_clean two-hosts-line
in_order two-hosts-line 'curl: second-host start' 'curl: single sign-on' 'curl: second-host account keycloak=live' 'curl: logout' 'keycloak-logout' \
  'curl: second-host account keycloak=ended file=absent'
[ "$(grep -c 'curl: sign-in form' "$state/log")" = 2 ] || refuse "two-hosts-line: the form was not posted once for the sign-in and once for the realm-logout pass"
prepare_case two-hosts-backchannel-fails
run_command two-hosts-backchannel-fails FAKE_BACKCHANNEL=fails-second-host
[ "$status" = 1 ] || refuse "two-hosts-backchannel-fails: exit $status, not 1"
grep -qE '^live:check: presentator red .*presentator-talk-account-after=204\) step=presentator-talk-sign-out$' "$output_file" ||
  refuse "two-hosts-backchannel-fails: the result line holds not the talk read-back and its step"
checked_app=hopin
echo "presentator: the sign-in tier signs in at both hosts with one password post (the realm-logout pass posts a second) and reads the second back after Keycloak's logout, and a back-channel that leaves the talk session standing is red"

# An app whose client declares a back-channel logout: the public host refuses the route, and a second sign-in's session ends
# with Keycloak's realm logout, read back after the app's own sign-out.
prepare_case realm-logout-proof
run_command realm-logout-proof
expect_result realm-logout-proof 0 green
kept_secret realm-logout-proof
left_clean realm-logout-proof
in_order realm-logout-proof 'curl: public back-channel' 'curl: logout' 'keycloak-logout'
{ between_logouts="$(sed -n '/^curl: logout$/,/^kubectl: keycloak-logout$/p' "$state/log")" &&
  grep -q 'curl: sign-in form' <<<"$between_logouts"; } ||
  refuse "realm-logout-proof: no second sign-in between the app's sign-out and Keycloak's logout"
echo "hopin: the public back-channel route is refused, and after the app's own sign-out a second sign-in ends with the realm logout and reads signed out"

prepare_case realm-logout-not-delivered
run_command realm-logout-not-delivered FAKE_BACKCHANNEL=fails
expect_result realm-logout-not-delivered 1 red
grep -qE '^live:check: hopin red .*account-after-realm-logout=204\) step=account-after-realm-logout$' "$output_file" ||
  refuse "realm-logout-not-delivered: the result line names not the account read-back and its step"
kept_secret realm-logout-not-delivered
[ "$(<"$state/enabled")" = false ] && [ ! -s "$state/credentials" ] || refuse "realm-logout-not-delivered: the person is enabled or holds a credential"
echo "hopin: a realm logout that leaves the app's session standing is red naming account-after-realm-logout, and the person is disabled"

# The session route answers 204 to a session that admits and 401 otherwise; any other code is red at the step that read
# it, the sign-in's or the sign-out's.
for code in 200 302 404 503; do
  case_name="signed-in-session-answers-$code"
  prepare_case "$case_name"
  run_command "$case_name" FAKE_SESSION_SIGNED_IN="$code"
  expect_result "$case_name" 1 red
  grep -qE "^live:check: hopin red \(.* callback=303 account=$code .*\) step=account\$" "$output_file" ||
    refuse "$case_name: the result line names not the session route's code and its step"
  kept_secret "$case_name"
  left_clean "$case_name"
done
echo "hopin: a session route that answers 200, 302, 404 or 503 to the sign-in is red naming account and the code, and the person is disabled"

for code in 204 200 302 404 503; do
  case_name="signed-out-session-answers-$code"
  prepare_case "$case_name"
  run_command "$case_name" FAKE_SESSION_SIGNED_OUT="$code"
  expect_result "$case_name" 1 red
  grep -qE "^live:check: hopin red \(.* sign-out=200 account-after=$code .*\) step=sign-out\$" "$output_file" ||
    refuse "$case_name: the result line names not the session route's code and its step"
  grep -q "may remain: .*the person's hopin session" "$output_file" || refuse "$case_name: the output names no hopin session"
  kept_secret "$case_name"
  left_clean "$case_name"
done
echo "hopin: a session route that answers 204, 200, 302, 404 or 503 after the sign-out is red naming sign-out and the code, and the person is disabled"

# A second host needs no more than its redirect URI in the client: it is signed in to by single sign-on and read back.
realm_with_a_second_host="$work_directory/realm-with-a-second-host.yaml"
yq '(.clients[] | select(.clientId == "hopin") | .redirectUris) += ["https://hopin-extra.hallucinai.de/auth/callback"]' \
  "$realm_file" >"$realm_with_a_second_host"
list_hosts "$realm_with_a_second_host" >"$work_directory/apps-with-a-second-host"
prepare_case added-second-host
run_command added-second-host REALM_FILE="$realm_with_a_second_host" FAKE_APPS="$work_directory/apps-with-a-second-host"
expect_result added-second-host 0 green
grep -qE ' hopin-extra-start=303 hopin-extra-sso=302 hopin-extra-callback=303 hopin-extra-account=204 .* hopin-extra-account-after=401\)$' "$output_file" ||
  refuse "added-second-host: the result line holds not the second host's sign-in and read-back"
kept_secret added-second-host
left_clean added-second-host
echo "hopin: a second redirect URI in the client alone makes the command sign in at that host and read it back"

# A public route that is not Cloudflare's block is red naming its step: a 2xx, a 403 the edge did not give (no ray header),
# and Traefik's 418, which means the request passed the edge and the zone's deny rule is gone.
public_back_channel_case() {
  local case_name="$1" expected_code="$2"
  shift 2
  prepare_case "$case_name"
  run_command "$case_name" "$@"
  expect_result "$case_name" 1 red
  grep -qE "^live:check: hopin red .*backchannel-refusal=$expected_code .*\\) step=backchannel-refusal\$" "$output_file" ||
    refuse "$case_name: the result line names not the refusal and its step"
  kept_secret "$case_name"
  left_clean "$case_name"
}
public_back_channel_case public-back-channel-answers 204 FAKE_EDGE_STATUS=204
public_back_channel_case public-back-channel-without-ray 403 FAKE_EDGE_RAY=none
public_back_channel_case public-back-channel-reaches-traefik 418 FAKE_EDGE_STATUS=418
echo "hopin: a public back-channel route that is not Cloudflare's 403 with its ray header (a 2xx, a 403 without the ray, Traefik's 418) is red naming backchannel-refusal, and the person is disabled"

realm_without_back_channel="$work_directory/realm-without-back-channel.yaml"
yq 'del(.clients[] | select(.clientId == "hopin") | .attributes["backchannel.logout.url"])' "$realm_file" >"$realm_without_back_channel"
prepare_case no-back-channel-declared
run_command no-back-channel-declared REALM_FILE="$realm_without_back_channel"
expect_result no-back-channel-declared 0 green
kept_secret no-back-channel-declared
left_clean no-back-channel-declared
no_event 'curl: public back-channel' || refuse "no-back-channel-declared: the edge refusal was probed"
! grep -qE 'backchannel-refusal|again-|realm-logout' "$output_file" || refuse "no-back-channel-declared: the result line holds a back-channel code"
[ "$(grep -c 'curl: sign-in form' "$state/log")" = 1 ] || refuse "no-back-channel-declared: the form was posted more than once"
echo "hopin: an app whose client declares no back-channel logout runs neither the edge refusal nor the realm-logout pass"

# ---------------------------------------------------------------------------- each exit that is not a success (hopin)
prepare_case transport-fails
run_command transport-fails FAKE_TRANSPORT_FAILS=start
expect_result transport-fails 1 red
kept_secret transport-fails
left_clean transport-fails
cleanup_order transport-fails
echo "a request that fails in transport is red with exit 1 and not the status of curl, and the person is disabled"

prepare_case start-fails-at-the-app
run_command start-fails-at-the-app FAKE_TRANSPORT_FAILS=start
grep -qE '^live:check: hopin red .*step=start$' "$output_file" || refuse "start-fails-at-the-app: the result line names not the step start"
echo "a failed start is named as the step start on the result line"

prepare_case foreign-callback
run_command foreign-callback FAKE_CALLBACK_URL=https://foreign.example/callback
expect_result foreign-callback 1 red
grep -q "the sign-in form returns to https://foreign.example/callback, not the callback of hopin" "$output_file" ||
  refuse "foreign-callback: the output does not name the foreign callback and the app"
kept_secret foreign-callback
left_clean foreign-callback
cleanup_order foreign-callback
echo "a sign-in form that returns to another address than the app's callback is red and names both, and the person is disabled"

prepare_case failed-password-write
run_command failed-password-write FAKE_FAIL=password
expect_result failed-password-write 1 red
kept_secret failed-password-write
left_clean failed-password-write
in_order failed-password-write 'write enabled=true' 'write enabled=false'
echo "a failed password write ends red after the enable, and the person is disabled"

prepare_case hopin-sign-out-fails
run_command hopin-sign-out-fails FAKE_LOGOUT_STATUS=502
[ "$status" = 1 ] || refuse "hopin-sign-out-fails: exit $status, not 1"
grep -q "may remain: .*the person's hopin session" "$output_file" || refuse "hopin-sign-out-fails: the output names no hopin session"
grep -qE '^live:check: hopin red .* step=sign-out$' "$output_file" || refuse "hopin-sign-out-fails: the result line does not end with step=sign-out"
kept_secret hopin-sign-out-fails
left_clean hopin-sign-out-fails
echo "a hopin sign-out that answers 502 is named, and the credential is still deleted and the person disabled"

prepare_case hopin-sign-out-fails-session-ends
run_command hopin-sign-out-fails-session-ends FAKE_LOGOUT_STATUS=502 FAKE_LOGOUT_ENDS_SESSION=true
[ "$status" = 1 ] || refuse "hopin-sign-out-fails-session-ends: exit $status, not 1"
grep -q "may remain: .*the person's hopin session" "$output_file" || refuse "hopin-sign-out-fails-session-ends: the output names no hopin session"
grep -q 'account-after=401' "$output_file" || refuse "hopin-sign-out-fails-session-ends: the account was not read back as signed out"
kept_secret hopin-sign-out-fails-session-ends
left_clean hopin-sign-out-fails-session-ends
echo "a hopin sign-out that answers 502 is named even when the account answers 401 after it"

prepare_case heal-sign-out-fails jar:skat
run_command heal-sign-out-fails FAKE_LOGOUT_STATUS=502
[ "$status" = 1 ] || refuse "heal-sign-out-fails: exit $status, not 1"
grep -q "may remain: .*the person's skat session" "$output_file" || refuse "heal-sign-out-fails: the output names no skat session"
[ "$(<"$state/enabled")" = false ] || refuse "heal-sign-out-fails: the person is enabled"
echo "a skat sign-out that fails during the first cleanup is still named after the run ends"

prepare_case credential-delete-fails
run_command credential-delete-fails FAKE_FAIL=delete-credential
[ "$status" = 1 ] || refuse "credential-delete-fails: exit $status, not 1"
grep -q "may remain: .*the person's password credential" "$output_file" || refuse "credential-delete-fails: the output names no credential"
kept_secret credential-delete-fails
left_clean credential-delete-fails credential
in_order credential-delete-fails 'keycloak-logout' 'write enabled=false'
echo "a credential that cannot be deleted is named, and the person is still disabled"

prepare_case read-back-fails
run_command read-back-fails FAKE_FAIL=person-read-2
expect_result read-back-fails 1 red
grep -q "may remain: .*the person, who may be enabled" "$output_file" || refuse "read-back-fails: the output names no person"
kept_secret read-back-fails
left_clean read-back-fails
echo "a read of the person that fails after the disable is named, and the person is disabled all the same"

# ------------------------------------------------------------------------------- what stops the run before a write
prepare_case first-read-fails
run_command first-read-fails FAKE_FAIL=person-read-1
expect_result first-read-fails 1 red
no_event 'write\|brute-force\|password-set\|credential-deleted\|keycloak-logout' ||
  refuse "first-read-fails: a write was made: $(paste -sd'|' "$state/log")"
echo "a first read of the person that fails ends red with no write"

refused_before_any_call() {
  local case_name="$1" change="$2" refusal="$3" realm_without="$work_directory/realm-$1.yaml"
  yq "$change" "$realm_file" >"$realm_without"
  prepare_case "$case_name" enabled
  run_command "$case_name" REALM_FILE="$realm_without"
  [ "$status" = 1 ] || refuse "$case_name: exit $status, not 1"
  grep -q "$refusal" "$output_file" || refuse "$case_name: the refusal does not say: $refusal"
  [ ! -s "$state/log" ] || refuse "$case_name: the stack was called: $(paste -sd'|' "$state/log")"
  [ "$(<"$state/enabled")" = true ] || refuse "$case_name: a person was written"
}
refused_before_any_call undeclared-person 'del(.users[] | select(.serviceAccountClientId == null))' "declares no person"
echo "a person the realm file does not declare is refused before any call"
refused_before_any_call undeclared-client 'del(.clients[] | select(.clientId == "hopin"))' "declares no client"
echo "a client the realm file does not declare is refused before any call"

# The hosts come from the client's redirect URIs, which must be usable.
presentator_client='.clients[] | select(.clientId == "presentator")'
checked_app=presentator
refused_before_any_call host-with-two-redirect-uris "($presentator_client | .redirectUris) += [\"https://presentator-talk.hallucinai.de/other\"]" "more than one redirect URI"
refused_before_any_call no-redirect-uri-at-the-base-origin "del($presentator_client | .redirectUris[0])" "no redirect URI at the baseUrl origin"
refused_before_any_call second-host-without-back-channel "del($presentator_client | .attributes[\"backchannel.logout.url\"])" "backchannel.logout.url"
refused_before_any_call redirect-uri-not-https "($presentator_client | .redirectUris[1]) = \"http://presentator-talk.hallucinai.de/auth/callback\"" "not an exact https"
refused_before_any_call three-hosts "($presentator_client | .redirectUris) += [\"https://presentator-extra.hallucinai.de/auth/callback\"]" "more than two hosts"
checked_app=hopin
echo "a client with two redirect URIs at a host or none at its baseUrl, with a second host without a back-channel, a redirect URI that is not exact https or more than two hosts is refused before any call, and each refusal names its cause"

prepare_case lock-held enabled
mkdir -m 700 "$runtime/live-check"
exec {lock_descriptor}>"$runtime/live-check/lock"
flock --nonblock "$lock_descriptor"
run_command lock-held
exec {lock_descriptor}>&-
expect_result lock-held 4 refused
grep -q "another run holds" "$output_file" || refuse "lock-held: the refusal names no other run"
[ ! -s "$state/log" ] || refuse "lock-held: the stack was called: $(paste -sd'|' "$state/log")"
[ "$(<"$state/enabled")" = true ] || refuse "lock-held: a person was written"
echo "a second run is refused with exit 4 and the result refused, with no call and no write"

prepare_case unavailable
run_command unavailable FAKE_DEPLOYMENT=unavailable
expect_result unavailable 3 skipped
! grep -qE 'write|brute-force|password-set|credential-deleted|keycloak-logout' "$state/log" || refuse "unavailable: a write was made: $(paste -sd'|' "$state/log")"
echo "an app that is not Available is skipped, exit 3, with no write"

prepare_case unavailable-after-heal enabled
run_command unavailable-after-heal FAKE_DEPLOYMENT=unavailable
expect_result unavailable-after-heal 3 skipped
left_clean unavailable-after-heal
for write in 'write enabled=true' 'brute-force' 'password-set'; do
  no_event "$write" || refuse "unavailable-after-heal: a write beyond the heal: $write"
done
echo "an app that is not Available is skipped after the heal, with no write beyond it"

# ----------------------------------------------------------------------------- what an untrapped earlier run left
# A run for hopin finds a person left enabled, or a jar of hopin or of another app, and cleans up first; the codes of a
# jar left by a killed run name its app.
declare -A heal_codes=([enabled]='' [jar:hopin]='hopin-sign-out=200 hopin-account-after=401' [jar:skat]='skat-sign-out=200 skat-account-after=401')
declare -A first_cleanup_event=([enabled]='keycloak-logout' [jar:hopin]='curl: logout' [jar:skat]='curl: logout')
for start in enabled jar:hopin jar:skat; do
  case_name="heal-${start/:/-}"
  prepare_case "$case_name" "$start"
  run_command "$case_name"
  expect_result "$case_name" 0 green
  kept_secret "$case_name"
  left_clean "$case_name"
  grep -q "leftovers were cleaned up first" "$output_file" || refuse "$case_name: the output says nothing of the heal"
  if [[ $start == enabled ]]; then
    ! grep -q '[a-z]*-sign-out=' "$output_file" || refuse "$case_name: the heal printed an app's sign-out code"
  else
    grep -q -- "${heal_codes[$start]}" "$output_file" || refuse "$case_name: the output holds not the codes '${heal_codes[$start]}'"
  fi
  in_order "$case_name" "${first_cleanup_event[$start]}" 'write enabled=false' 'brute-force-cleared' 'write enabled=true' 'curl: callback'
  echo "a person left $start by an earlier run is cleaned up before the new run writes"
done

# ------------------------------------------------------------------------------------ what the command refuses to start
prepare_case other-group
echo '[{"path": "/apps/hopin"}, {"path": "/added-in-the-console"}]' >"$state/groups"
run_command other-group
[ "$status" = 1 ] || refuse "other-group: exit $status, not 1"
grep -q "remove the membership the file does not declare" "$output_file" || refuse "other-group: the refusal names no remedy"
grep -q '^live:check: hopin red' "$output_file" || refuse "other-group: no red result line"
no_event 'write\|brute-force\|password-set\|keycloak-logout\|deployment' || refuse "other-group: a write or a read past the refusal: $(paste -sd'|' "$state/log")"
[ "$(<"$state/enabled")" = false ] || refuse "other-group: the person was enabled"
echo "live groups that differ from the file are refused with no write, naming the remedy"

for unusable in "" nosuchapp; do
  checked_app="$unusable"
  prepare_case "usage-${unusable:-no-argument}"
  run_command "usage-${unusable:-no-argument}"
  [ "$status" = 1 ] || refuse "usage-${unusable:-no-argument}: exit $status, not 1"
  [ "$(sed -n 1p "$output_file")" = 'usage: mise run live:check <app> [--tier journeys --checkout <dir>]' ] || refuse "usage-${unusable:-no-argument}: not the plain usage"
  ! grep -q '^live:check: ' "$output_file" || refuse "usage-${unusable:-no-argument}: a result line"
  for contract in "${contracts[@]}"; do
    grep -q "^apps: .*\b${contract%% *}\b" "$output_file" || refuse "usage-${unusable:-no-argument}: the apps do not name ${contract%% *}"
  done
  [ ! -s "$state/log" ] || refuse "usage-${unusable:-no-argument}: the stack was called: $(paste -sd'|' "$state/log")"
done
checked_app=hopin
echo "no argument and an unknown app print the usage and the app names, with no stack call and no result line"
