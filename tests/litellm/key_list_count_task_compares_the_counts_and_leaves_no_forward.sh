#!/usr/bin/env bash
# tests/litellm/key_list_count_equals_key_table_rows.sh, the step the operator runs on the PC, reads /key/list through a
# port-forward, prints both counts with its verdict, exits 0 when they are equal and 1 when they differ, and leaves no
# forward running. Against a fake kubectl and curl.
# Usage: mise exec -- tests/litellm/key_list_count_task_compares_the_counts_and_leaves_no_forward.sh
set -euo pipefail
repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=fake_litellm.sh
source "$repository_root/tests/litellm/fake_litellm.sh"
work_directory="$(mktemp -d)"
finish() {
  local pid
  [ ! -f "$work_directory/forwards" ] || while read -r pid; do kill "$pid" 2>/dev/null || true; done <"$work_directory/forwards"
  rm -rf "$work_directory"
}
trap finish EXIT
fake_bin="$work_directory/bin"
mkdir "$fake_bin"
install_fake_litellm "$fake_bin"

# The fake forward's sleep records its pid, which is the forward's.
cat >"$work_directory/forward_sleep" <<'FAKE'
#!/usr/bin/env bash
echo "$$" >>"$FAKE_FORWARDS"
exec sleep "$@"
FAKE
chmod +x "$work_directory/forward_sleep"
cat >"$work_directory/answers" <<'FAKE'
answer() {
  case "$*" in
    *"exec postgres-0 "*"cat /etc/postgres-checks/key-tables") echo LiteLLM_VerificationToken ;;
    *"exec postgres-0 "*" psql "*) echo "3 1" ;;
    *) return 1 ;;
  esac
}
FAKE
# The command reads the reply's body alone, so the route ends the fake curl before it adds a status line.
cat >"$work_directory/routes" <<'FAKE'
route() {
  [ "$1" = "/key/list?size=1" ] || return 1
  printf '{"total_count":%s}' "$FAKE_TOTAL"
  exit 0
}
FAKE
export FAKE_ANSWERS="$work_directory/answers" FAKE_ROUTES="$work_directory/routes" FAKE_MASTER_KEY=sk-fake-master-key-0001 \
  FAKE_REAL_SLEEP="$work_directory/forward_sleep" FAKE_FORWARDS="$work_directory/forwards"

# compare <total /key/list counts> <status> <verdict>: one run of the command on a table of 3 rows, one of them unlisted.
compare() {
  local output status=0 forward
  fresh_fake_state "$1"
  : >"$FAKE_FORWARDS"
  output="$(FAKE_TOTAL="$1" "$repository_root/tests/litellm/key_list_count_equals_key_table_rows.sh" litellm 2>&1)" ||
    status=$?
  [ "$status" = "$2" ] || fail "the command exited $status, not $2, with '$output'"
  [[ $output == *"holds 3 rows"*"2 it lists; LiteLLM lists $1: $3" ]] || fail "the command printed '$output'"
  forward="$(<"$FAKE_FORWARDS")"
  [ -n "$forward" ] || fail "the command started no forward"
  ! kill -0 "$forward" 2>/dev/null || fail "the command left its forward running"
  echo "$output (exit $status)"
}
compare 2 0 equal
compare 3 1 DIFFERS
