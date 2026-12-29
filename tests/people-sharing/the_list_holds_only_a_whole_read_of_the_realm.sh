#!/usr/bin/env bash
# the_list_holds_only_a_whole_read_of_the_realm.sh: runs the poll loop of infrastructure/people-sharing with the values of
# its Deployment against a fake Keycloak (fake_keycloak.py) and a fake sleep that holds the loop between two reads, so
# each read is one step. A whole read lists every account whose choice is yes, a disabled one included, and every
# service account in /agents, also when the realm holds more than one page of them and changes meanwhile; a person who
# stands in /agents is no agent account and keeps their choice, and the log counts them. A read any part of which failed,
# came up short, answered a choice other than exactly yes or a member of /agents without a name writes no list, and so
# does a /agents with members but no service account; the token is reused between reads, no choice but yes is ever asked
# for, and the log holds no id, username or e-mail.
# A request that outlasts its time limit is cut, and a TERM ends the loop with status 0.
# Needs yq, jq, curl and python3, and no cluster.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
layer="$repository_root/infrastructure/people-sharing"
work="$(mktemp -d)"
steps="$work/steps"
list="$work/list/sharing.json"
log="$work/poll.log"
requests="$work/requests.log"
state="$work/state.json"
loop_pid=""
fake_pid=""
cleanup() {
  [ -z "$loop_pid" ] || kill -KILL "$loop_pid" 2>/dev/null || true
  [ -z "$fake_pid" ] || kill "$fake_pid" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

# poll_value <name>: the value the Deployment gives the poll container's environment variable.
poll_value() {
  NAME="$1" yq 'select(.kind == "Deployment") | .spec.template.spec.containers[] | select(.name == "poll")
    | .env[] | select(.name == strenv(NAME)) | .value' "$layer/people-sharing.yaml"
}
realm="$(poll_value REALM)"
client_id="$(poll_value CLIENT_ID)"
attribute="$(poll_value AGENTS_ATTRIBUTE)"
issuer="https://auth.example.invalid/realms/$realm"

mkdir "$steps" "$work/list" "$work/bin"
printf '%s' "fake-client-secret" >"$work/client-secret"
# 150 accounts at yes, one of them disabled, one at no and 101 service accounts, one of them disabled: more of each than
# the 100 entries of one page by Keycloak's default. /agents holds every service account, and by mistake a person at yes
# and the person at no.
jq --null-input --arg realm "$realm" --arg client_id "$client_id" --arg issuer "$issuer" --arg attribute "$attribute" \
  --rawfile client_secret "$work/client-secret" '
  def account($kind; $number; $choice): {id: "id-\($kind)-\($number)", username: "user-\($kind)-\($number)",
    email: "user-\($kind)-\($number)@example.invalid", enabled: ($number != 7),
    attributes: (if $choice then {($attribute): [$choice]} else {} end)};
  [range(1; 151) | account("yes"; .; "yes")] as $yes
  | [range(1; 102) | account("agent"; .; null) | .username |= sub("^user-"; "service-account-")] as $agents
  | {realm: $realm, client_id: $client_id, client_secret: $client_secret, issuer: $issuer,
     profile_attributes: ["username", $attribute], users: ($yes + [account("no"; 1; "no")] + $agents),
     agent_members: ([$agents[].id] + ["id-yes-3", "id-no-1"]), members_delay: 0, fault: ""}' >"$state"
# change <jq filter>: the realm as the next read finds it.
change() {
  jq --arg attribute "$attribute" "$1" "$state" >"$state.next"
  mv "$state.next" "$state"
}

# The loop sleeps after each read, so the nth call of sleep means the nth read ended; it then waits for its release.
cat >"$work/bin/sleep" <<'SLEEP'
#!/usr/bin/env bash
tick=$(($(cat "$STEPS/ticks" 2>/dev/null || echo 0) + 1))
echo "$tick" >"$STEPS/ticks.next"
mv "$STEPS/ticks.next" "$STEPS/ticks"
while [ ! -e "$STEPS/release-$tick" ] && kill -0 "$PPID" 2>/dev/null; do /bin/sleep 0.05; done
SLEEP
chmod +x "$work/bin/sleep"

python3 -I -B "$repository_root/tests/people-sharing/fake_keycloak.py" "$state" "$requests" >"$work/port" &
fake_pid=$!
timeout 30 bash -c 'until [ -s "$0" ]; do sleep 0.05; done' "$work/port" || fail "the fake Keycloak did not start"

tick=0
# read_ended: returns once the loop sleeps after its next read.
read_ended() {
  tick=$((tick + 1))
  timeout 60 bash -c 'until [ "$(cat "$0" 2>/dev/null || echo 0)" -ge "$1" ]; do sleep 0.05; done' "$steps/ticks" "$tick" || {
    cat "$log" >&2
    fail "the loop did not finish its read $tick"
  }
}
# next_read: lets the loop take one more read and returns once it ended; sets before and after to the seconds around it.
next_read() {
  before="$(date +%s)"
  touch "$steps/release-$tick"
  read_ended
  after="$(date +%s)"
}

before="$(date +%s)"
env PATH="$work/bin:$PATH" STEPS="$steps" KEYCLOAK_URL="http://127.0.0.1:$(<"$work/port")" REALM="$realm" \
  CLIENT_ID="$client_id" CLIENT_SECRET_FILE="$work/client-secret" AGENTS_ATTRIBUTE="$attribute" LIST_FILE="$list" \
  sh "$layer/scripts/people_sharing.sh" >"$log" 2>&1 &
loop_pid=$!
read_ended
after="$(date +%s)"

# expected_list: the served list of the state, without valid_until, as the state's choices give it.
expected_list() {
  jq --sort-keys --arg attribute "$attribute" '{version: 1, issuer,
    agents: ([.users[] | select(.attributes[$attribute] == ["yes"]) | .id] | sort), public: [],
    agent_accounts: ([.agent_members[] | select(startswith("id-agent-"))] | sort)}' "$state"
}
# whole_list <what happened before>: the list is the state's and ends 60 seconds after the start of its read.
whole_list() {
  local started
  [ -e "$list" ] || { cat "$log" >&2; fail "$1: the read wrote no list"; }
  [ "$(jq --sort-keys 'del(.valid_until)' "$list")" = "$(expected_list)" ] || fail "$1: the list is not the realm's"
  started=$(($(jq '.valid_until | fromdate' "$list") - 60))
  [ "$started" -ge "$before" ] && [ "$started" -le "$after" ] ||
    fail "$1: valid_until is not 60 seconds after the start of the read"
}

whole_list "the first read"
echo "the first read lists $(jq '.agents | length' "$list") accounts at yes and $(jq '.agent_accounts | length' "$list") agent accounts, disabled ones included, and nobody in public"
jq --exit-status '.agents | index("id-yes-7") != null' "$list" >/dev/null || fail "the disabled account at yes is not in agents"
jq --exit-status '.agent_accounts | index("id-agent-7") != null' "$list" >/dev/null ||
  fail "the disabled agent account is not in agent_accounts"
jq --exit-status '(.agents | index("id-yes-3") != null) and (.agent_accounts | index("id-yes-3") == null)' \
  "$list" >/dev/null || fail "the person at yes in /agents does not keep their yes, or is an agent account"
jq --exit-status '(.agents | index("id-no-1") == null) and (.agent_accounts | index("id-no-1") == null)' \
  "$list" >/dev/null || fail "the person at no in /agents does not keep their no, or is an agent account"
grep -qF "101 agent accounts, 2 other members of /agents" "$log" ||
  fail "the log does not count the two people in /agents: $(<"$log")"
echo "a person in /agents is no agent account, keeps their choice and is counted in the log"

change '(.users[] | select(.id == "id-yes-1") | .attributes[$attribute]) = ["no"]'
next_read
whole_list "a switch to no"
jq --exit-status '.agents | index("id-yes-1") == null' "$list" >/dev/null || fail "the switch to no is not in the next list"
echo "a switch to no is gone from the next list"

[ "$(grep -c '^POST ' "$requests")" = 1 ] || fail "two reads signed in $(grep -c '^POST ' "$requests") times, not once"
[ "$(grep -c 'group-by-path' "$requests")" = 1 ] || fail "two reads looked /agents up more than once"
echo "two reads signed in once and looked /agents up once"

# refused <what is wrong> <jq change>: a read of the changed realm writes no list, and a read of the realm as it was
# writes it again.
refused() {
  cp "$state" "$work/state.before"
  change "$2"
  rm -f -- "$list"
  next_read
  [ ! -e "$list" ] || fail "$1: the read wrote a list"
  cp "$work/state.before" "$state"
  next_read
  whole_list "after $1"
  echo "$1: no new list"
}

refused "the user listing fails" '.fault = "user_listing_fails"'
refused "the listing returns fewer distinct ids than the count" '.fault = "user_listing_repeats"'
refused "the count is higher than the listing" '.fault = "count_is_one_higher"'
refused "the count answers no number" '.fault = "count_is_no_number"'
grep -qF "the accounts at yes were not counted" "$log" || fail "the failed count is not named: $(<"$log")"
refused "an answered account holds Yes, not exactly yes" '(.users[] | select(.id == "id-yes-2") | .attributes[$attribute]) = ["Yes"]'
refused "the /agents member listing fails" '.fault = "member_listing_fails"'
refused "the /agents member listing answers no list" '.fault = "member_listing_is_no_list"'
refused "the /agents member listing ends mid-body" '.fault = "member_listing_is_cut_short"'
: >"$log"
refused "a member of /agents has no name" 'del(.users[] | select(.id == "id-agent-3") | .username)'
grep -qF "a member of /agents has no name" "$log" || fail "the member without a name is not named: $(<"$log")"
: >"$log"
refused "/agents holds people alone" '.agent_members = ["id-yes-3", "id-no-1"]'
grep -qF "no member of /agents is a service account" "$log" || fail "the group of people alone is not named: $(<"$log")"
cp "$state" "$work/state.before"
change '.agent_members = []'
rm -f -- "$list"
next_read
whole_list "an empty /agents"
cp "$work/state.before" "$state"
next_read
echo "an empty /agents: a list with no agent account"
: >"$log"
refused "the realm's user profile lacks the served attribute" '.profile_attributes = ["username"]'
grep -qF "lacks the attribute $attribute" "$log" || fail "the missing attribute is not named: $(<"$log")"

# whole_or_none <what happens> <fault> <list key> <id that holds the whole time>: the next list, if one is written, holds it.
whole_or_none() {
  cp "$state" "$work/state.before"
  change ".fault = \"$2\""
  rm -f -- "$list"
  next_read
  [ ! -e "$list" ] || jq --exit-status --arg id "$4" ".$3 | index(\$id) != null" "$list" >/dev/null ||
    fail "$1: the written list omits $4"
  cp "$work/state.before" "$state"
  next_read
  echo "$1: whole or none"
}
whole_or_none "a switch each way between two user pages" user_switches_between_pages agents id-yes-102
whole_or_none "a member leaves between two member pages" member_leaves_between_pages agent_accounts id-agent-101

change '.members_delay = 3'
rm -f -- "$list"
next_read
whole_list "a slow read"
# A stamp taken at the read's end is at least 3 seconds after before; 2 leaves a loaded machine a second of slack.
[ "$(($(jq '.valid_until | fromdate' "$list") - 60))" -le "$((before + 2))" ] ||
  fail "a slow read: valid_until is not 60 seconds after the start of the read"
change '.members_delay = 0'
echo "a slow read: valid_until counts from its start"

refused "the /agents members do not answer within the time limit" '.members_delay = 8'

# The token of the earlier read is still held, so the first read meets the refusal at a read and the second at sign-in.
change '.fault = "token_refused"'
rm -f -- "$list"
next_read
next_read
[ ! -e "$list" ] || fail "a refused token: a read wrote a list"
change '.fault = ""'
next_read
whole_list "after a refused token"
echo "a refused token: no new list, at a read and at the sign-in"

kill "$fake_pid"
wait "$fake_pid" 2>/dev/null || true
fake_pid=""
rm -f -- "$list"
next_read
[ ! -e "$list" ] || fail "an unreachable Keycloak: the read wrote a list"
echo "an unreachable Keycloak: no new list"

# The shell runs the trap once the sleep it waits on is released.
kill -TERM "$loop_pid"
touch "$steps/release-$tick"
status=0
wait "$loop_pid" || status=$?
loop_pid=""
[ "$status" = 0 ] || fail "a TERM: the loop ended with status $status, not 0"
echo "a TERM ends the loop with status 0"

query="q=$attribute:yes"
users_requests="$(grep -E '^GET [^ ]*/users(/count)?\?' "$requests")"
[ -n "$users_requests" ] && ! grep -vqE "[?&]$query(&|\$)" <<<"$users_requests" ||
  fail "a user listing or count was asked without $query"
echo "every user listing and count asked for $query only"

if grep -qE 'id-(yes|no|agent)-|user-(yes|no|agent)-|service-account-|@example[.]invalid' "$log"; then
  fail "the log holds an id, a username or an e-mail"
fi
grep -qF "accounts at yes" "$log" || fail "the log holds no count"
echo "the log holds counts and no id, username or e-mail"
