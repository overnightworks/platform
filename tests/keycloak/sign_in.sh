# shellcheck shell=bash
# Sourced after admin_api.sh or admin_requests.sh by the scripts under tests/keycloak/ that request a client's tokens:
# the authorization code with PKCE and the refresh grant of the standard flow for a client of REALM_FILE, and the grants
# of a client the caller made. It needs scratch, and password_file and person to sign in. use_client, which needs
# admin_api.sh, or client and use_client_secret name the client the other functions work on, and the token answers go to
# response_file.
# shellcheck source=../../scripts/keycloak_login_form.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/keycloak_login_form.sh"

verifier_file="$scratch/verifier"
code_file="$scratch/code"
refresh_file="$scratch/refresh-token"
cookie_jar="$scratch/cookies"
response_file="$scratch/response"
secret_file="$scratch/client-secret"
base_url="$local_url/realms/$realm/protocol/openid-connect"

# claims_of <token>: the token's claims as one JSON line.
claims_of() { jwt_part 2 "$1" | jq --compact-output .; }

# use_client <clientId>: sets client, its entry of REALM_FILE as JSON, the scope that asks for all it lists, its first
# redirect_uri and, for a confidential client, client_auth with the live secret, which stays in its file. The scope leaves
# out each one that holds a role of the client account: a sign-in that asks for it holds that role in every ordinary
# token, which no sign-in of an app does.
use_client() {
  client="$1"
  entry="$(CLIENT="$client" yq --output-format json '.clients[] | select(.clientId == strenv(CLIENT))' "$REALM_FILE")"
  [ -n "$entry" ] || fail "$REALM_FILE declares no client $client"
  local account_scopes
  account_scopes="$(file_account_scopes | jq --raw-input . | jq --slurp --compact-output .)"
  scope="$(jq --raw-output --argjson account "$account_scopes" \
    '["openid"] + (.defaultClientScopes // []) + (.optionalClientScopes // []) - $account | join(" ")' <<<"$entry")"
  redirect_uri="$(jq --raw-output '.redirectUris[0]' <<<"$entry")"
  client_auth=()
  [ "$(jq --raw-output '.publicClient // false' <<<"$entry")" != false ] || use_client_secret
}

# use_client_secret: sets client_auth to the live secret of the confidential client, which stays in its file.
use_client_secret() {
  live_client_secret_to_file "$client" "$secret_file"
  client_auth=(--data-urlencode "client_secret@$secret_file")
}

# request_token <curl argument>...: a token request of the client answered into the response file; fails naming the
# status, never the body.
request_token() {
  local status
  status="$(curl --silent --show-error --output "$response_file" --write-out '%{http_code}' \
    --data-urlencode "client_id=$client" "${client_auth[@]}" "$@" "$base_url/token")"
  [ "$status" = 200 ] || fail "the token endpoint answered $status for $client, not 200"
}

# sign_in: the authorization code flow with PKCE as a browser drives it, with the consent a client asks for; leaves the
# code in its file.
sign_in() {
  local challenge state page="$scratch/page.html" status location consent_input consent_field consent_code
  openssl rand -hex 32 | tr -d '\n' >"$verifier_file"
  challenge="$(openssl dgst -sha256 -binary <"$verifier_file" | openssl base64 -A | tr '+/' '-_' | tr -d '=')"
  state="$(openssl rand -hex 8)"
  : >"$cookie_jar"
  status="$(curl --silent --show-error --output "$page" --write-out '%{http_code}' --cookie-jar "$cookie_jar" --cookie "$cookie_jar" \
    --get --data-urlencode "client_id=$client" --data-urlencode "redirect_uri=$redirect_uri" --data response_type=code \
    --data-urlencode "scope=$scope" --data code_challenge_method=S256 --data-urlencode "code_challenge=$challenge" \
    --data "state=$state" "$base_url/auth")"
  [ "$status" = 200 ] || fail "the login page of $client answered $status, not 200"
  status="$(post_form "$page" "$local_url" --data-urlencode "username=$person" --data-urlencode password@- <"$password_file")"
  [ "${status%% *}" = 302 ] || fail "the sign-in of $client answered ${status%% *}, not a redirect"
  location="${status#* }"
  if [ "${location%%\?*}" != "$redirect_uri" ]; then
    # The client asks for a consent: its page is read from the redirect and accepted with the code it carries.
    status="$(curl --silent --show-error --output "$page" --write-out '%{http_code}' --cookie-jar "$cookie_jar" --cookie "$cookie_jar" \
      --config <(curl_url "$local_url$(sed -E 's#^https?://[^/]+##' <<<"$location")"))"
    [ "$status" = 200 ] || fail "the page after the sign-in of $client answered $status, not 200"
    # Keycloak's releases name the consent page's code field code or session_code, and it is posted under its name.
    consent_input="$(grep -oE '<input[^>]*name="(session_)?code"[^>]*' "$page" | head -n 1 || true)"
    consent_field="$(sed -n 's/.*name="\([^"]*\)".*/\1/p' <<<"$consent_input")"
    consent_code="$(sed -n 's/.*value="\([^"]*\)".*/\1/p' <<<"$consent_input")"
    [ -n "$consent_code" ] || fail "the sign-in of $client redirects to ${location%%\?*}, not $redirect_uri, and asks no consent"
    status="$(post_form "$page" "$local_url" --config <(printf 'data-urlencode = "%s=%s"\n' "$consent_field" "$consent_code") --data accept=Yes)"
    [ "${status%% *}" = 302 ] || fail "the consent of $client answered ${status%% *}, not a redirect"
    location="${status#* }"
  fi
  [ "${location%%\?*}" = "$redirect_uri" ] || fail "the sign-in of $client ends at ${location%%\?*}, not $redirect_uri"
  [ "$(sed -n 's/.*[?&]state=\([^&]*\).*/\1/p' <<<"$location")" = "$state" ] || fail "the sign-in of $client returns another state"
  sed -n 's/.*[?&]code=\([^&]*\).*/\1/p' <<<"$location" | tr -d '\n' >"$code_file"
  [ -s "$code_file" ] || fail "the sign-in of $client returns no code"
}

# exchange_code: the tokens for the code of the last sign_in.
exchange_code() {
  request_token --data grant_type=authorization_code --data-urlencode "code@$code_file" \
    --data-urlencode "redirect_uri=$redirect_uri" --data-urlencode "code_verifier@$verifier_file"
}

# refresh_grant [<curl argument>...]: new tokens for the refresh token of the last answer.
refresh_grant() {
  jq --exit-status --join-output .refresh_token "$response_file" >"$refresh_file" ||
    fail "the token answer for $client holds no refresh token"
  request_token --data grant_type=refresh_token --data-urlencode "refresh_token@$refresh_file" "$@"
}
