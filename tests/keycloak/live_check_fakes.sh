# shellcheck shell=bash
# Sourced by the cells that drive `mise run live:check` against fakes: a fake kubectl, whose kcadm answers from a small
# model of the realm's test person, and a fake curl, which models each app's sign-in routes and Keycloak's login form. The
# caller sets repository_root, sources tests/failure.sh and runs its cases with prepare_case and run_command, or with its
# own run of set_run_environment's.
# shellcheck source=../litellm/own_session.sh
source "$repository_root/tests/litellm/own_session.sh"
work_directory="$(mktemp -d)"
# end_the_fakes: ends the processes the fakes left (the drive's straggler) and removes the run's files.
end_the_fakes() {
  jobs -p | xargs -r kill 2>/dev/null || true
  cat "$work_directory"/state-*/straggler 2>/dev/null | xargs -r kill 2>/dev/null || true
  rm -rf "$work_directory"
}
trap end_the_fakes EXIT
fake_bin="$work_directory/bin"
mkdir "$fake_bin"
realm_file="$repository_root/infrastructure/keycloak/realm.yaml"
realm="$(yq '.realm' "$realm_file")"
person="$(yq '.users[] | select(.serviceAccountClientId == null) | .username' "$realm_file")"
keycloak_origin=https://auth.example.invalid

# The apps' routes as each app's own code answers them at the release platform runs: start 303, callback 303, sign-out
# POST checked by Origin, the account route 200 signed in and 401 otherwise. Per row: the app, which is its client in
# realm.yaml; where a sign-in starts; the account route; the sign-out; its Deployment; and a page that answers 200 signed
# in or not and so cannot be the account route (-: none).
contracts=(
  # hopin 2026.11.23.2 on webauth v0.45.0: its own routes
  "hopin /auth/start /api/account /logout hopin/hopin -"
  # skat 2026.11.20.1 on webauth v0.42.0: src/skat/web/constants.py:15-55
  "skat /auth/start /api/account /logout skat/skat -"
  # board 2026.12.05.1: its sign-in start, account and sign-out are skat's
  "board /auth/start /api/account /logout board/board -"
  # presentator 2026.12.07.1 on webauth v0.57.0: src/presentator/api/auth.py:111-116 serves the start at /auth/start (LOBBY_SIGN_IN), preference_api.py:27; /api/session answers 200 signed out
  "presentator /auth/start /api/account /logout presentator/web /api/session"
  # songmaker v2026.12.06.3: sign-in at /auth/start and sign-out at /logout, no redirects; its head (songmaker#3447): the account route is GET /api/auth/me, any non-API path answers the page shell 200
  "songmaker /auth/start /api/auth/me /logout songmaker/web /auth/me"
)
# A second host of an app's client, which has the app's start route and its callback but no sign-out. Per row: the app, the
# host's first DNS label, the session check, the Accept header it needs and the code it answers a signed-in session.
second_host_contracts=(
  # presentator 04d58a8 on webauth v0.46.0: api/auth.py TALK_SIGN_IN and api/talk.py serve the start and the callback of the talk host; docs/co-presenter.md CP2 gives /copresenter/who
  "presentator presentator-talk /copresenter/who application/json 404"
)
# One line per host for the fake curl: the host's name (an app, or a second host's label), its client in realm.yaml, its
# origin and callback, the app's start route, the session check, the sign-out (-: none), the Deployment, a decoy page, the
# code a signed-in session gets and the Accept header the check needs (-: none).
apps_file="$work_directory/apps"
for contract in "${contracts[@]}"; do
  read -r contract_app contract_routes <<<"$contract"
  origin="$(APP="$contract_app" yq '.clients[] | select(.clientId == strenv(APP)) | .baseUrl' "$realm_file")"
  callback="$(APP="$contract_app" yq '.clients[] | select(.clientId == strenv(APP)) | .redirectUris[0]' "$realm_file")"
  echo "$contract_app $contract_app ${origin%/} $callback $contract_routes 200 -" >>"$apps_file"
done
for contract in "${second_host_contracts[@]}"; do
  read -r contract_app contract_label contract_check contract_accept contract_code <<<"$contract"
  callback="$(APP="$contract_app" LABEL="$contract_label" yq '.clients[] | select(.clientId == strenv(APP)) | .redirectUris[] | select(test("^https://" + strenv(LABEL) + "[.]"))' "$realm_file")"
  start="$(awk -v wanted="$contract_app" '$1 == wanted { print $5 }' "$apps_file")"
  echo "$contract_label $contract_app ${callback%/auth/callback} $callback $start $contract_check - - - $contract_code $contract_accept" >>"$apps_file"
done

# What both fakes share: the event log, the violation file and the scan of their own arguments and environment, which
# holds no 48-digit hex string (the password's shape) and not the password once the realm model has recorded it.
cat >"$work_directory/fake_lib.sh" <<'FAKE'
log_event() { echo "$1" >>"$FAKE_STATE/log"; }
# log_call <line>: every call of kubectl and curl, reads included, one line each.
log_call() { echo "$1" >>"$FAKE_STATE/calls"; }
violate() { echo "$1" >>"$FAKE_STATE/violation"; }
scan_arguments_and_environment() {
  local name="$1" known="" shape='(^|[^0-9a-f])[0-9a-f]{48}($|[^0-9a-f])'
  shift
  [ ! -s "$FAKE_STATE/password" ] || known="$(<"$FAKE_STATE/password")"
  if [[ " $* " =~ $shape ]] || { [ -n "$known" ] && [[ "$*" == *"$known"* ]]; }; then violate "$name: a password in an argument"; fi
  local environment
  environment="$(env)"
  if grep -Eq "$shape" <<<"$environment" || { [ -n "$known" ] && grep -qF -- "$known" <<<"$environment"; }; then violate "$name: a password in the environment"; fi
  if [ -s "$FAKE_STATE/cookie-values" ]; then
    while read -r known; do
      [[ " $* " != *"$known"* ]] || violate "$name: a cookie value in an argument"
    done <"$FAKE_STATE/cookie-values"
  fi
}
# signal_at <event>: the first time the run reaches an event FAKE_SIGNAL_AT names, sends FAKE_SIGNAL to the process group
# of the run, which leads its session, before the call does its work. kubectl is a Go program, which takes a TERM although
# it was started with it ignored.
signal_at() {
  [[ " ${FAKE_SIGNAL_AT:-} " == *" $1 "* && ! -e "$FAKE_STATE/signalled-$1" ]] || return 0
  local group
  group="$(ps -o sid= -p "$$" | tr -d ' ')"
  [ "$group" != "$FAKE_CELL_SESSION" ] || { violate "a signal at $1 of a run without a session of its own"; return 0; }
  : >"$FAKE_STATE/signalled-$1"
  if [ "$FAKE_SIGNAL" = TERM ] && [ "${0##*/}" = kubectl ]; then
    go_tool_terms "$group"
  else
    kill "-$FAKE_SIGNAL" -- "-$group"
  fi
}
# hold_until <file> <what did not happen>: holds the call until the file is there; after 10 seconds, which end within the
# call's own limit, the case fails.
hold_until() {
  local deadline=$((SECONDS + 10))
  until [ -e "$1" ]; do
    [ "$SECONDS" -lt "$deadline" ] || { violate "$2"; return 0; }
    sleep 0.01
  done
}
# at_event <event>: signal_at, and, at the event FAKE_MARK_AT names, the file in_terminal waits for, then holds the call
# until in_terminal has typed or closed.
at_event() {
  signal_at "$1"
  [ "${FAKE_MARK_AT:-}" != "$1" ] || [ -e "$FAKE_STATE/marked" ] || {
    echo "$1" >"$FAKE_STATE/marked"
    hold_until "$FAKE_STATE/marked.acted" "the terminal did not act while the call at $1 was under way"
  }
}
FAKE
declare -f go_tool_terms >>"$work_directory/fake_lib.sh"

# The realm model. State files: enabled (true or false), required (the person's required actions as JSON), credentials
# (one id per line), groups (the person's groups as Keycloak lists them), keycloak-session and session-<app> (present
# while the session exists), password (what the reset wrote). FAKE_FAIL names the one write that fails, which prints what
# kcadm prints then: the request's URL with the person's id; person-read-<n> fails the n-th read of the person.
# FAKE_ENABLE_HANGS=<seconds> makes the enable ignore TERM and last that long, noting while it lives the time
# (microseconds since the epoch) in the enable-alive file of the case. FAKE_DISABLE_AWAITS_THE_PROMPT=true holds the
# disable until the command in in_terminal has returned. FAKE_PASSWORD_LANDS=late lets the password
# write land only once a cleanup that did not wait for it would have disabled the person, or after 5 seconds.
# FAKE_DEPLOYMENT=unavailable makes the app's Deployment,
# named by FAKE_DEPLOYMENT_REF, not Available. Keycloak's logout of the person reaches every app's back-channel, which ends
# their sessions, unless FAKE_BACKCHANNEL=fails (every app's) or fails-second-host (the sessions at an app's own host end,
# the second hosts' stay).
cat >"$fake_bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
source "$FAKE_LIB"
arguments=("$@")
scan_arguments_and_environment kubectl "$@"
log_call kubectl
case " ${arguments[*]} " in
  *" get deployment "*)
    [[ " ${arguments[*]} " == *" --namespace ${FAKE_DEPLOYMENT_REF%/*} get deployment ${FAKE_DEPLOYMENT_REF#*/} "* ]] ||
      { echo "fake kubectl: no such Deployment" >&2; log_event "kubectl: no such deployment"; exit 1; }
    at_event deployment-read
    log_event "kubectl: deployment read"
    if [ "${FAKE_DEPLOYMENT:-available}" = unavailable ]; then echo False; else echo True; fi
    exit 0 ;;
esac
for index in "${!arguments[@]}"; do
  [ "${arguments[$index]}" = /opt/keycloak/bin/kcadm.sh ] && break
done
kcadm_arguments=("${arguments[@]:$((index + 1))}")
call="${kcadm_arguments[*]}"
state() { cat "$FAKE_STATE/$1"; }
# fail_write <path below the person>: fails the write under way.
fail_write() {
  echo "Resource not found for url: http://localhost:8080/admin/realms/$FAKE_REALM/users/person-id$1" >&2
  exit 1
}
case "$call" in
  "get users --target-realm "*"--query search="*)
    if [[ "$call" == *"--offset 0 "* ]]; then echo '[{"id": "person-id", "username": "'"$FAKE_PERSON"'"}]'; else echo '[]'; fi ;;
  "get users/person-id --target-realm "*)
    read_number=$(($(cat "$FAKE_STATE/person-reads" 2>/dev/null || echo 0) + 1))
    echo "$read_number" >"$FAKE_STATE/person-reads"
    [ "${FAKE_FAIL:-}" != "person-read-$read_number" ] || fail_write ""
    echo "{\"id\": \"person-id\", \"username\": \"$FAKE_PERSON\", \"enabled\": $(state enabled), \"requiredActions\": $(state required)}" ;;
  "get users/person-id/groups "*) state groups ;;
  "get users/person-id/credentials "*)
    echo "[$(sed 's/.*/{"id": "&", "type": "password"}/' "$FAKE_STATE/credentials" | paste -sd, -)]" ;;
  "get users/person-id/sessions "*)
    if [ -e "$FAKE_STATE/keycloak-session" ]; then echo '[{"id": "session-id"}]'; else echo '[]'; fi ;;
  "delete attack-detection/brute-force/users/person-id "*)
    at_event brute-force
    log_event "kubectl: brute-force-cleared" ;;
  "update users/person-id --target-realm "*)
    body="$(cat)"
    [ -z "$(<"$FAKE_STATE/password")" ] || [[ "$body" != *"$(<"$FAKE_STATE/password")"* ]] || violate "kubectl: the password in a write that is no reset"
    enabled="$(yq -p json '.enabled' <<<"$body")"
    if [ "$enabled" = true ]; then
      at_event enable
      if [ -n "${FAKE_ENABLE_HANGS:-}" ]; then
        trap '' TERM
        deadline=$((SECONDS + FAKE_ENABLE_HANGS))
        while [ "$SECONDS" -lt "$deadline" ]; do
          echo "${EPOCHREALTIME/[.,]/}" >>"$FAKE_STATE/enable-alive"
          sleep 0.1
        done
        exit 0
      fi
      [ "${FAKE_FAIL:-}" != enable ] || fail_write ""
      yq -p json -o json -I0 '.requiredActions' <<<"$body" >"$FAKE_STATE/enable-required-actions"
    else
      at_event disable
      [ "${FAKE_DISABLE_AWAITS_THE_PROMPT:-}" != true ] ||
        hold_until "$FAKE_STATE/marked.returned" "the command did not return while the cleanup ran"
    fi
    echo "$enabled" >"$FAKE_STATE/enabled"
    yq -p json -o json -I0 '.requiredActions' <<<"$body" >"$FAKE_STATE/required"
    log_event "kubectl: write enabled=$enabled" ;;
  "update users/person-id/reset-password --target-realm "*)
    body="$(cat)"
    at_event password-write
    if [ "${FAKE_PASSWORD_LANDS:-}" = late ]; then
      for _ in $(seq 500); do
        ! grep -qx 'kubectl: write enabled=false' "$FAKE_STATE/log" || break
        sleep 0.01
      done
    fi
    [ "${FAKE_FAIL:-}" != password ] || fail_write /reset-password
    yq -p json '.value' <<<"$body" >"$FAKE_STATE/password"
    touch "$FAKE_STATE/password-on-kcadm-stdin"
    echo credential-new >"$FAKE_STATE/credentials"
    log_event "kubectl: password-set" ;;
  "delete users/person-id/credentials/"*)
    [ "${FAKE_FAIL:-}" != delete-credential ] || fail_write /credentials
    : >"$FAKE_STATE/credentials"
    log_event "kubectl: credential-deleted" ;;
  "create users/person-id/logout "*)
    at_event keycloak-logout
    rm -f "$FAKE_STATE/keycloak-session"
    case "${FAKE_BACKCHANNEL:-}" in
      fails) ;;
      fails-second-host) while read -r host_name host_app _; do [ "$host_name" != "$host_app" ] || rm -f "$FAKE_STATE/session-$host_name"; done <"$FAKE_APPS" ;;
      *) rm -f "$FAKE_STATE"/session-* ;;
    esac
    log_event "kubectl: keycloak-logout" ;;
  *) echo "fake kubectl: unexpected $call" >&2; exit 1 ;;
esac
FAKE

# The apps' routes (the lines of FAKE_APPS) and Keycloak's login form. The form accepts the password the realm model
# recorded and only for an enabled person with a credential and no required action; FAKE_SIGNIN=refused makes it answer
# the page again, and returns to the request's redirect_uri unless FAKE_CALLBACK_URL names another; a request that carries the
# Keycloak session cookie while the realm session exists is sent on to its redirect_uri without a form; FAKE_LOGOUT_STATUS sets an app's sign-out answer, which ends the session only when it is 200 unless
# FAKE_LOGOUT_ENDS_SESSION is set and never when FAKE_LOGOUT_KEEPS_SESSION is (the app clears its cookie only);
# FAKE_JAR_GARBAGE=true adds a jar line of the app's host that no cookie format reads at every host's callback and =second-host at the
# second host's only; FAKE_TRANSPORT_FAILS=start makes the request to an app's start fail the way curl's
# timeout does (exit 28); FAKE_EDGE_STATUS sets the answer of the public back-channel route (403, Cloudflare's block) and FAKE_EDGE_RAY=none leaves its cf-ray header out; FAKE_SECOND_HOST sets what a second host does wrong: start-502 and transport-fails at its start,
# login-page (Keycloak asks for the form again), foreign-callback (Keycloak returns to another address) and refused-session
# (its callback answers 303 and starts no session); FAKE_SECOND_HOST_CODE sets the code its session check answers a signed-in
# session.
cat >"$fake_bin/curl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
# An ampersand in a redirect address stays itself in the write-out format (bash 5.2 reads it as the match).
shopt -u patsub_replacement 2>/dev/null || true
source "$FAKE_LIB"
scan_arguments_and_environment curl "$@"
format="" jar="" cookie_file="" url="" headers=() data_given=false password_stdin=false
while [ $# -gt 0 ]; do
  case "$1" in
    --silent | --show-error) ;;
    --max-time | --output) shift ;;
    --cookie) cookie_file="$2"; shift ;;
    --write-out) format="$2"; shift ;;
    --cookie-jar) jar="$2"; shift ;;
    --config) url="$(sed -n 's/^url = "\(.*\)"$/\1/p' "$2")"; shift ;;
    --header) headers+=("$2"); shift ;;
    --data) data_given=true; shift ;;
    --data-urlencode) [ "$2" != password@- ] || password_stdin=true; data_given=true; shift ;;
    *) echo "fake curl: unexpected argument" >&2; exit 1 ;;
  esac
  shift
done
log_call "curl $url"
code="" redirect="" body="" ray=""
# jar_has_session: the jar holds the app's session cookie for the host of the request.
jar_has_session() {
  [ -s "$cookie_file" ] && awk -F'\t' -v host="#HttpOnly_${app_origin#*//}" -v value="$FAKE_COOKIE_VALUE" '$1 == host && $7 == value { found = 1 } END { exit !found }' "$cookie_file"
}
sent_header() { local header; for header in "${headers[@]}"; do [ "$header" != "$1" ] || return 0; done; return 1; }
app_matched=false
while read -r app_name app_client app_origin app_callback app_start app_account app_logout _ app_decoy app_code app_accept; do
  case "$url" in "$app_origin"/*) app_matched=true; break ;; esac
done <"$FAKE_APPS"
second_host=false
[ "$app_logout" != - ] || second_host=true
if [ "$app_matched" = true ]; then
  case "$url" in
    "$app_origin$app_start")
      log_event "curl: start"
      if [ "$second_host" = true ]; then
        log_event "curl: second-host start"
        [ "${FAKE_SECOND_HOST:-}" != transport-fails ] || exit 28
      else
        [ "${FAKE_TRANSPORT_FAILS:-}" != start ] || exit 28
      fi
      code=303 redirect="$FAKE_KEYCLOAK_ORIGIN/realms/$FAKE_REALM/protocol/openid-connect/auth?client_id=$app_client&state=fake-state&redirect_uri=$app_callback"
      [ "$second_host" != true ] || [ "${FAKE_SECOND_HOST:-}" != start-502 ] || code=502 redirect="" ;;
    "$app_callback?"*)
      log_event "curl: callback"
      if [ "$second_host" != true ] || [ "${FAKE_SECOND_HOST:-}" != refused-session ]; then
        touch "$FAKE_STATE/session-$app_name"
        printf '#HttpOnly_%s\tFALSE\t/\tTRUE\t0\tsession\t%s\n%s\tFALSE\t/\tFALSE\t4102444800\ttheme\tdark\n' "${app_origin#*//}" "$FAKE_COOKIE_VALUE" "${app_origin#*//}" >>"$jar"
        case "${FAKE_JAR_GARBAGE:-}:$second_host" in
          true:* | second-host:true) printf '#HttpOnly_%s\tFALSE\t/\tTRUE\t0\tsession\t%s\textra\n' "${app_origin#*//}" "$FAKE_COOKIE_VALUE" >>"$jar" ;;
        esac
      fi
      code=303 redirect="$app_origin/" ;;
    "$app_origin$app_account")
      if [ "$second_host" = true ]; then
        [ -e "$FAKE_STATE/keycloak-session" ] && realm_session=live || realm_session=ended
        compgen -G "${XDG_RUNTIME_DIR:?}/live-check/storage-state-*" >/dev/null && storage_state=present || storage_state=absent
        log_event "curl: second-host account keycloak=$realm_session file=$storage_state"
        sent_header "Accept: $app_accept" || violate "curl: $app_name's session check without Accept: $app_accept"
        app_code="${FAKE_SECOND_HOST_CODE:-$app_code}"
      else
        log_event "curl: account"
      fi
      if [ -e "$FAKE_STATE/session-$app_name" ] && jar_has_session; then code="$app_code"; else code=401; fi ;;
    "$app_origin$app_logout")
      at_event logout
      if [ -n "$jar" ]; then log_event "curl: logout writable"; else log_event "curl: logout read-only"; fi
      log_event "curl: logout"
      sent_header "Origin: $app_origin" || violate "curl: a sign-out without $app_name's own Origin"
      code="${FAKE_LOGOUT_STATUS:-200}"
      if { [ "$code" = 200 ] || [ -n "${FAKE_LOGOUT_ENDS_SESSION:-}" ]; } && [ -z "${FAKE_LOGOUT_KEEPS_SESSION:-}" ]; then rm -f "$FAKE_STATE/session-$app_name"; fi
      # A sign-out clears the cookies of its own host only, as the cookie the app expires does.
      if [ "$code" = 200 ] && [ -n "$jar" ]; then
        awk -F'\t' -v http_only="#HttpOnly_${app_origin#*//}" -v host="${app_origin#*//}" '$1 != http_only && $1 != host' "$jar" >"$jar.rest"
        mv "$jar.rest" "$jar"
      fi ;;
    "$app_origin/auth/backchannel-logout")
      # The zone's deny rule answers before any app, with a ray header; FAKE_EDGE_STATUS and FAKE_EDGE_RAY set another answer.
      at_event back-channel
      log_event "curl: public back-channel"
      [ -z "$cookie_file" ] || violate "curl: the public back-channel request carried a cookie jar"
      code="${FAKE_EDGE_STATUS:-403}" ray="${FAKE_EDGE_RAY:-fake-ray}" ;;
    "$app_origin$app_decoy") code=200 ;;
    *) echo "fake curl: unexpected request" >&2; exit 1 ;;
  esac
else
  case "$url" in
    "$FAKE_KEYCLOAK_ORIGIN/realms/$FAKE_REALM/protocol/openid-connect/auth?"*)
      redirect_uri="$(sed -n 's/.*[?&]redirect_uri=\([^&]*\).*/\1/p' <<<"$url")"
      if [ -n "$cookie_file" ] && grep -q "$FAKE_KEYCLOAK_COOKIE_VALUE" "$cookie_file" && [ -e "$FAKE_STATE/keycloak-session" ] &&
        [ "${FAKE_SECOND_HOST:-}" != login-page ]; then
        log_event "curl: single sign-on"
        [ "${FAKE_SECOND_HOST:-}" != foreign-callback ] || redirect_uri=https://foreign.example/callback
        code=302 redirect="$redirect_uri?code=FAKECODE3&state=fake-state"
      else
        log_event "curl: login page"
        code=200
        body="<html><form action=\"$FAKE_KEYCLOAK_ORIGIN/realms/$FAKE_REALM/login-actions/authenticate?session_code=FAKECODE&amp;execution=1&amp;redirect_uri=$redirect_uri\" method=\"post\"></form></html>"
      fi ;;
    "$FAKE_KEYCLOAK_ORIGIN/realms/$FAKE_REALM/login-actions/authenticate?"*)
      log_event "curl: sign-in form"
      [ "$password_stdin" = true ] || violate "curl: the form was posted without the password on stdin"
      posted="$(cat)"
      code=200
      if [ "$posted" = "$(<"$FAKE_STATE/password")" ] && [ "$(<"$FAKE_STATE/enabled")" = true ] && [ -s "$FAKE_STATE/credentials" ] &&
        [ "$(<"$FAKE_STATE/required")" = '[]' ] && [ "${FAKE_SIGNIN:-}" != refused ]; then
        touch "$FAKE_STATE/password-on-curl-stdin" "$FAKE_STATE/keycloak-session"
        printf '%s\tFALSE\t/realms/\tTRUE\t0\tKEYCLOAK_SESSION\t%s\n' "${FAKE_KEYCLOAK_ORIGIN#*//}" "$FAKE_KEYCLOAK_COOKIE_VALUE" >>"$jar"
        redirect_uri="$(sed -n 's/.*[?&]redirect_uri=\([^&]*\).*/\1/p' <<<"$url")"
        code=302 redirect="${FAKE_CALLBACK_URL:-$redirect_uri}?code=FAKECODE2&state=fake-state"
      fi ;;
    *) echo "fake curl: unexpected request" >&2; exit 1 ;;
  esac
fi
format="${format//'%{http_code}'/$code}"
format="${format//'%header{cf-ray}'/${ray/#none/}}"
printf '%s%s' "$body" "${format//'%{redirect_url}'/$redirect}"
FAKE
# The gate and the process listing. probe-run runs the command it wraps (its arguments after -k K CAP) and passes a TERM on
# to it at each HUP, INT or TERM it gets, and then, as the real one, answers 129, 130 or 143 for that signal whatever the
# command ends with and says, or, with FAKE_GATE_STATUS, answers that status without running it; when the command has ended
# it ends the drive's group too, as the end of the real probe-run's namespace does; FAKE_GATE_STATUS=KILL makes it end itself
# by the KILL, FAKE_GATE_KILLED_AFTER_TERM=true, once the command it passed the TERM to has ended, by the KILL, and
# FAKE_GATE_K_PASSES=true sends the command the KILL in place of the TERM, as when K passes. ps is the real one, except that
# FAKE_FAIL=listing makes the listing of every process fail and that the first process listing which finds the drive's
# straggler gone writes its time (microseconds since the epoch) to the straggler-gone file of the case.
cat >"$fake_bin/probe-run" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
# The command starts the gate in the background, where bash ignores INT and cannot trap it.
[ -n "${FAKE_GATE_TAKES_INT:-}" ] || exec env --default-signal=INT FAKE_GATE_TAKES_INT=true "$0" "$@"
source "$FAKE_LIB"
scan_arguments_and_environment probe-run "$@"
log_event "probe-run: $*"
[ "${FAKE_GATE_STATUS:-}" != KILL ] || kill -KILL $$
[ -z "${FAKE_GATE_STATUS:-}" ] || exit "$FAKE_GATE_STATUS"
[ "$1" = -k ] || { violate "probe-run: no -k K CAP before the command"; exit 2; }
shift 3
status=0 signal_status=""
"$@" &
command_pid=$!
# pass_on <status of the signal>
pass_on() {
  signal_status="$1"
  log_event "probe-run: term"
  local passed=TERM
  [ "${FAKE_GATE_K_PASSES:-}" != true ] || passed=KILL
  kill "-$passed" "$command_pid" 2>/dev/null || true
}
trap 'pass_on 129' HUP
trap 'pass_on 130' INT
trap 'pass_on 143' TERM
wait "$command_pid" || status=$?
while kill -0 "$command_pid" 2>/dev/null; do wait "$command_pid" && status=0 || status=$?; done
[ "${FAKE_GATE_KILLED_AFTER_TERM:-}" != true ] || kill -KILL $$
[ ! -e "$FAKE_STATE/drive-group" ] || kill -KILL -- "-$(<"$FAKE_STATE/drive-group")" 2>/dev/null || true
exit "${signal_status:-$status}"
FAKE
cat >"$fake_bin/ps" <<'FAKE'
#!/usr/bin/env bash
[ "$*" != "-e -o pgid=,stat=" ] || [ "${FAKE_FAIL:-}" != listing ] || exit 1
[ "$*" = "-e -o pgid=,stat=" ] && [ -e "${FAKE_STATE:-/nonexistent}/straggler-term" ] && [ ! -e "$FAKE_STATE/straggler-gone" ] || exec "__REAL_PS__" "$@"
status=0
"__REAL_PS__" "$@" || status=$?
[[ "$("__REAL_PS__" -o stat= -p "$(<"$FAKE_STATE/straggler")" 2>/dev/null)" =~ ^[^Z] ]] || echo "${EPOCHREALTIME/[.,]/}" >"$FAKE_STATE/straggler-gone"
exit "$status"
FAKE
# mise: `mise -C <checkout> ...` is the app's own mise, run by the command under env -i, which holds no FAKE_ variable,
# so it finds the case through the state-current link. `tasks ls` lists the checkout's mise.toml; `run live:journeys`
# is the drive, which records what it received, leaves one process behind in its group (one that ignores TERM when the case's
# straggler-mode file says ignores-term, and then it writes the time of the TERM it ignores, in microseconds since the
# epoch, to the straggler-term file) and then ends as the case's drive-mode file says: exit:<n>, or
# signal:<name>:<outer|inner>, which sends that signal to the outermost or innermost live_check.sh above it and holds
# until the drive's stop ends it (the leader itself ignores TERM when the case has a leader-ignores-term file, so only the
# KILL ends it), or signal:KILL:self, where the leader ends itself by the KILL. Every other call is the real mise's.
cat >"$fake_bin/mise" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
[ "${1:-}" = -C ] || exec "__REAL_MISE__" "$@"
export FAKE_STATE
FAKE_STATE="$(readlink -f "__WORK__/state-current")"
source "__WORK__/fake_lib.sh"
checkout="$2"
shift 2
for name in KUBECONFIG XDG_RUNTIME_DIR; do
  [ -z "${!name:-}" ] || violate "mise: $name reaches the app's command"
done
environment="$(env)"
if grep -q '^MISE_' <<<"$environment"; then violate "mise: a mise variable reaches the app's command"; fi
case "$*" in
  "tasks ls --name-only")
    log_event "mise: tasks of the checkout"
    "__YQ__" -p toml '.tasks // {} | keys | .[]' "$checkout/mise.toml" ;;
  "run live:journeys --origin "*" --storage-state "*)
    scan_arguments_and_environment drive "$@"
    origin="$4" state_file="$6"
    log_event "drive: started"
    echo $$ >"$FAKE_STATE/drive-group"
    # What the app's command prints stays out of the command's output.
    echo "the drive printed this"; echo "the drive printed this" >&2
    password="$(<"$FAKE_STATE/password")"
    ! grep -rqF -- "$password" "${state_file%/*}" || violate "drive: the password stands in a file of the run"
    {
      echo "origin $origin"
      echo "checkout $checkout"
      echo "environment $(tr '\0' '\n' </proc/$$/environ | cut -d= -f1 | sort | paste -sd' ' -)"
      echo "path $PATH"
      echo "mode $(stat -c %a "$state_file")"
      echo "cookies $("__YQ__" -p json '.cookies[] | [.name, .domain, .path, .expires, .httpOnly, .secure, .sameSite] | join(",")' "$state_file" | paste -sd' ' -)"
      echo "origins $("__YQ__" -p json '.origins | length' "$state_file")"
      echo "jar $(cut -f1 "${state_file%/*}"/cookies-* | paste -sd' ' -)"
      for descriptor in /proc/$$/fd/*; do
        [ "$(readlink "$descriptor")" != "${state_file%/*}/lock" ] || echo "lock inherited"
        echo "holds $(readlink "$descriptor")"
      done
    } >"$FAKE_STATE/drive-record"
    # A process the drive leaves behind in its group, as a browser would; on TERM it says whether the storage state still stood.
    (
      set +e
      if [ "$(cat "$FAKE_STATE/straggler-mode" 2>/dev/null)" = ignores-term ]; then
        trap 'echo "${EPOCHREALTIME/[.,]/}" >"$FAKE_STATE/straggler-term"' TERM
      else
        trap 'compgen -G "${state_file%/*}/storage-state-*" >/dev/null && file=present || file=absent; log_event "drive: stopped file=$file"; exit 0' TERM
      fi
      : >"$FAKE_STATE/straggler-ready"
      while :; do sleep 0.05; done
    ) >/dev/null 2>&1 &
    echo $! >"$FAKE_STATE/straggler"
    until [ -e "$FAKE_STATE/straggler-ready" ]; do sleep 0.01; done
    mode="$(<"$FAKE_STATE/drive-mode")"
    case "$mode" in
      exit:*) exit "${mode#exit:}" ;;
    esac
    pid=$PPID outer="" inner=""
    while [ "$pid" -gt 1 ]; do
      arguments="$(ps -o args= -p "$pid")"
      if [[ "$arguments" =~ ^[^\ ]*bash\ [^\ ]*live_check\.sh\  ]]; then
        if [[ "$arguments" == *" inside-gate"* ]]; then inner="$pid"; else outer="$pid"; fi
      fi
      pid="$(ps -o ppid= -p "$pid" | tr -d ' ')"
    done
    # The group's TERM reaches the leader's own wait only through its trap, so what it waits for ignores TERM.
    (trap '' TERM; exec sleep 600) &
    sleeper=$!
    if [ -e "$FAKE_STATE/leader-ignores-term" ]; then
      trap '' TERM
    else
      trap 'kill -KILL "$sleeper" 2>/dev/null; log_event "drive: terminated"; exit 143' TERM
    fi
    case "$mode" in
      signal:*:outer) IFS=: read -r _ signal _ <<<"$mode"; kill -"$signal" "$outer" ;;
      signal:*:inner) IFS=: read -r _ signal _ <<<"$mode"; kill -"$signal" "$inner" ;;
      signal:KILL:self) kill -KILL "$sleeper"; kill -KILL $$ ;;
    esac
    wait "$sleeper" ;;
  *) violate "mise: unexpected call $*"; exit 1 ;;
esac
FAKE
sed -i "s|__WORK__|$work_directory|g; s|__REAL_MISE__|$(command -v mise)|; s|__YQ__|$(command -v yq)|g" "$fake_bin/mise"
sed -i "s|__REAL_PS__|$(command -v ps)|" "$fake_bin/ps"
chmod +x "$fake_bin"/*
# mise puts its own kubectl before PATH and the command falls back to the PC's kubeconfig, so neither may be reachable.
export PATH="$fake_bin:$PATH" MISE_DISABLE_TOOLS=kubectl,flux,flux2 KUBECONFIG=/nonexistent
for tool in kubectl curl probe-run ps mise; do
  [ "$(command -v "$tool")" = "$fake_bin/$tool" ] || fail "$tool on PATH is not the fake"
done

# prepare_case <name> [start]: the state of the model before a run: the person as the realm file leaves it, or, for
# start=enabled, as an untrapped run left it (enabled, a credential, both sessions), or, for start=jar:<app>, with the cookie
# jar and session of each host of the app, or for start=jar-lobby:<app> of its first host only.
prepare_case() {
  state="$work_directory/state-$1"
  runtime="$work_directory/runtime-$1"
  mkdir "$state" "$work_directory/tmp-$1"
  mkdir -m 700 "$runtime"
  output_file="$work_directory/output-$1"
  echo false >"$state/enabled"
  echo '["TERMS_AND_CONDITIONS"]' >"$state/required"
  : >"$state/credentials"
  : >"$state/password"
  : >"$state/log"
  printf '%s\n%s\n' "$cookie_value" "$keycloak_cookie_value" >"$state/cookie-values"
  echo exit:0 >"$state/drive-mode"
  ln -sfn "$state" "$work_directory/state-current"
  PERSON="$person" yq --output-format json --indent 0 '[(.users[] | select(.username == strenv(PERSON)) | .groups[]) | {"path": .}]' \
    "$realm_file" >"$state/groups"
  case "${2:-}" in
    enabled)
      echo true >"$state/enabled"
      echo credential-left >"$state/credentials"
      touch "$state/keycloak-session" "$state/session-$checked_app" ;;
    jar:* | jar-lobby:*)
      mkdir -m 700 "$runtime/live-check"
      : >"$runtime/live-check/cookies-${2#*:}"
      while read -r host_name host_client host_origin _; do
        [ "$host_client" = "${2#*:}" ] || continue
        [ "$host_name" = "$host_client" ] || [ "${2%%:*}" = jar ] || continue
        printf '#HttpOnly_%s\tFALSE\t/\tTRUE\t0\tsession\t%s\n' "${host_origin#*//}" "$cookie_value" >>"$runtime/live-check/cookies-${2#*:}"
        touch "$state/session-$host_name"
      done <"$apps_file" ;;
  esac
}
cookie_value=SECRETCOOKIEVALUE
keycloak_cookie_value=KEYCLOAKCOOKIEVALUE
# app_host <app>: the host of the app's origin, which is the domain of its cookies.
app_host() { awk -v wanted="$1" '$1 == wanted { sub(/^https?:\/\//, "", $3); print $3 }' "$apps_file"; }
# The app the command checks, its argument; empty is no argument.
checked_app=hopin
# The arguments after the app: --tier and --checkout for a journeys run.
live_check_arguments=()
# set_run_environment <name>: sets run_environment to what a run of the case gets.
set_run_environment() {
  local deployment
  # An app the table does not hold (no argument, an unknown one) has no Deployment.
  read -r deployment < <(awk -v wanted="$checked_app" '$1 == wanted { print $8 }' "$apps_file") || true
  run_environment=(XDG_RUNTIME_DIR="$runtime" TMPDIR="$work_directory/tmp-$1" FAKE_STATE="$state"
    FAKE_LIB="$work_directory/fake_lib.sh" FAKE_PERSON="$person" FAKE_REALM="$realm" FAKE_APPS="$apps_file"
    FAKE_DEPLOYMENT_REF="$deployment" FAKE_KEYCLOAK_ORIGIN="$keycloak_origin" FAKE_COOKIE_VALUE="$cookie_value"
    FAKE_KEYCLOAK_COOKIE_VALUE="$keycloak_cookie_value" FAKE_CELL_SESSION="$(ps -o sid= -p "$$" | tr -d ' ')")
}
# run_command <name> <environment assignment>...: runs the command for checked_app; sets status.
run_command() {
  local name="$1"
  shift
  set_run_environment "$name"
  status=0
  (cd "$repository_root" && env "${run_environment[@]}" "$@" \
    mise run live:check ${checked_app:+"$checked_app"} "${live_check_arguments[@]}") >"$output_file" 2>&1 || status=$?
}
show_output() { sed 's/^/  /' "$output_file" >&2; }
refuse() { show_output; fail "$1"; }
# event_line <pattern>: the line number of the first event that matches.
event_line() { grep -n -m 1 -- "$1" "$state/log" | cut -d: -f1 || true; }
# no_event <pattern>: the log holds no matching event.
no_event() { ! grep -q -- "$1" "$state/log"; }
# in_order <case> <pattern>...: the first event of each pattern comes after the one before.
in_order() {
  local name="$1" earlier=0 line pattern
  shift
  for pattern in "$@"; do
    line="$(event_line "$pattern")"
    [ -n "$line" ] && [ "$line" -gt "$earlier" ] || refuse "$name: '$pattern' is missing or out of order: $(paste -sd'|' "$state/log")"
    earlier="$line"
  done
}
# kept_secret <case>: the password stands in no output and no file of the run and no fake saw it anywhere but stdin; a
# cookie, a code and the person's id stand in no output.
kept_secret() {
  local name="$1" password
  [ ! -s "$state/violation" ] || refuse "$name: $(paste -sd';' "$state/violation")"
  password="$(<"$state/password")"
  if [ -n "$password" ]; then
    ! grep -rqF -- "$password" "$output_file" "$runtime" "$work_directory/tmp-$name" || refuse "$name: the password is in an output or a file of the run"
    [ "${#password}" = 48 ] || refuse "$name: the password is not 48 hex digits"
  fi
  ! grep -qE "$cookie_value|$keycloak_cookie_value|FAKECODE" "$output_file" || refuse "$name: a cookie or code is in the output"
  ! grep -q person-id "$output_file" || refuse "$name: the person's id is in the output"
}
# no_job_notice <case>: no bash job notice and no path of the drive stands in the output.
no_job_notice() {
  ! grep -qE 'Killed|storage-state|line [0-9]+:' "$output_file" || refuse "$1: a job notice or a path of the drive is in the output"
}
# process_alive <pid>: the process lives and is no zombie.
process_alive() { [[ "$(ps -o stat= -p "$1" 2>/dev/null)" =~ ^[^Z] ]]; }
# left_clean <case> [credential]: the person is disabled with no session and, unless a credential is named, no
# credential, and no app's jar is left.
left_clean() {
  local name="$1"
  [ "$(<"$state/enabled")" = false ] || refuse "$name: the person is enabled"
  ! compgen -G "$state/session-*" >/dev/null && [ ! -e "$state/keycloak-session" ] || refuse "$name: a session remains"
  { [ "${2:-}" = credential ] || [ ! -s "$state/credentials" ]; } || refuse "$name: a credential remains"
  ! compgen -G "$runtime/live-check/cookies-*" >/dev/null || refuse "$name: a cookie jar remains"
  ! compgen -G "$runtime/live-check/storage-state-*" >/dev/null || refuse "$name: a storage state remains"
  ! compgen -G "$runtime/live-check/handed-over-*" >/dev/null || refuse "$name: a handed-over marker remains"
  ! process_alive "$(cat "$state/straggler" 2>/dev/null || echo 0)" || refuse "$name: a process of the drive remains"
}
expect_result() {
  local name="$1" expected_status="$2" result="$3"
  [ "$status" = "$expected_status" ] || refuse "$name: exit $status, not $expected_status"
  grep -qE "^live:check: $checked_app $result( |\$)" "$output_file" || refuse "$name: no result line '$result'"
}
# cleanup_order <case>: sign-out at the app, Keycloak's sessions, the credential, the disable.
cleanup_order() { in_order "$1" 'curl: logout' 'keycloak-logout' 'credential-deleted' 'write enabled=false'; }
