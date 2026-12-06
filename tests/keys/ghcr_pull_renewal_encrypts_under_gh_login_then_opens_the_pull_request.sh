#!/usr/bin/env bash
# Spec: OPS-59: the paste of a red ghcr-pull ends in an open pull request in platform-secrets.
# Drive scripts/ghcr_pull_renew.sh against fakes of gh and mise: it asks gh for the login, runs secrets:put-registry for
# ghcr.io and that login in the checkout of platform-secrets, then secrets:pull-request there, and stops with the exit of
# the step that failed, opening no pull request after a failed put or a failed login lookup.
# Usage: tests/keys/ghcr_pull_renewal_encrypts_under_gh_login_then_opens_the_pull_request.sh
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
world="$(mktemp -d)"
trap 'rm -rf "$world"' EXIT
mkdir -p "$world/bin" "$world/home/git/platform-secrets"
cat >"$world/bin/gh" <<'FAKE'
#!/usr/bin/env bash
echo "gh $*" >>"$CALLS"
[ ! -e "$WORLD/gh.fails" ] || exit 1
echo a-login
FAKE
cat >"$world/bin/mise" <<'FAKE'
#!/usr/bin/env bash
echo "mise $* (in ${PWD#"$WORLD"/})" >>"$CALLS"
[ "$*" != "run secrets:put-registry ghcr.io a-login" ] || [ ! -e "$WORLD/put.fails" ] || exit 4
FAKE
chmod +x "$world"/bin/*

for scenario in works login-fails put-fails; do
  rm -f "$world/gh.fails" "$world/put.fails"
  : >"$world/calls"
  case "$scenario" in
    login-fails) : >"$world/gh.fails" ;;
    put-fails) : >"$world/put.fails" ;;
  esac
  status=0
  env -i "PATH=$world/bin:/usr/bin:/bin" "HOME=$world/home" "WORLD=$world" "CALLS=$world/calls" \
    bash "$repository_root/scripts/ghcr_pull_renew.sh" >/dev/null 2>&1 || status=$?
  echo "$scenario: status $status; calls: $(tr '\n' '|' <"$world/calls")"
  case "$scenario" in
    works)
      [ "$status" = 0 ] || fail "the renewal ended with $status"
      expected="gh api user --jq .login|mise run secrets:put-registry ghcr.io a-login (in home/git/platform-secrets)|mise run secrets:pull-request ghcr-pull renewed (in home/git/platform-secrets)|" ;;
    login-fails)
      [ "$status" = 1 ] || fail "the exit is $status, not 1"
      expected="gh api user --jq .login|" ;;
    put-fails)
      [ "$status" = 4 ] || fail "the exit is $status, not 4"
      expected="gh api user --jq .login|mise run secrets:put-registry ghcr.io a-login (in home/git/platform-secrets)|" ;;
  esac
  [ "$(tr '\n' '|' <"$world/calls")" = "$expected" ] || fail "$scenario: the calls are not '$expected'"
done
