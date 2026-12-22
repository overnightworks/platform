#!/usr/bin/env bash
# Drive the task `mise run backup:fetch` against a fake kubectl, for the outcomes the cluster cannot arrange: a latest
# snapshot that is no custom-format dump ends the task non-zero, names the file and leaves no file behind, while a dump
# stays at mode 0600. A relative file is the caller's, and one inside the checkout is refused before any call and before
# any file is made; a name that ends in a slash, passes through a missing directory, even one that leads out of the
# checkout, or is empty writes nothing and is not called one inside the checkout.
# Usage: mise exec -- tests/backup/backup_fetch_deletes_a_file_that_holds_no_custom_format_dump.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
work_directory="$(mktemp -d)"
trap 'rm -rf "$work_directory"' EXIT
fake_bin="$work_directory/bin"
mkdir "$fake_bin"

# The fake answers what the task reads; FAKE_DUMP is what the restic container prints for the file the snapshot holds.
cat >"$fake_bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >>"$FAKE_CALLS"
case "$*" in
  *"get cronjob restore-test"*)
    printf '%s' '{"spec":{"jobTemplate":{"spec":{"template":{"spec":{"volumes":[{"name":"restore"}],"initContainers":[{"image":"restic","securityContext":{}}]}}}}}}' ;;
  *"create --filename -"*) cat >/dev/null ;;
  *"get pod"*) printf Running ;;
  *" exec "*) printf '%s' "$FAKE_DUMP" ;;
  *"delete pod"*) ;;
  *) echo "fake kubectl: unexpected $*" >&2; exit 1 ;;
esac
FAKE
chmod +x "$fake_bin/kubectl"

# fetch <dump content> <file> [<caller's directory in the repository>]: sets task_status and task_output.
task_status=0
task_output=
fetch() {
  task_status=0
  : >"$work_directory/calls"
  task_output="$(cd "$repository_root/${3:-.}" && PATH="$fake_bin:$PATH" MISE_DISABLE_TOOLS=kubectl KUBECONFIG=/nonexistent \
    FAKE_CALLS="$work_directory/calls" FAKE_DUMP="$1" mise run backup:fetch somewhere "$2" 2>&1)" || task_status=$?
}

not_a_dump="$work_directory/not_a_dump"
fetch "SQLite format 3" "$not_a_dump"
{ [ "$task_status" = 1 ] && [[ $task_output == *"$not_a_dump holds no custom-format dump; it is deleted"* ]]; } ||
  fail "a file that holds no dump ended $task_status with '$task_output'"
[ ! -e "$not_a_dump" ] || fail "the file that holds no dump was left behind"
echo "backup:fetch ends non-zero naming a file that holds no custom-format dump and deletes it"

a_dump="$work_directory/a_dump"
fetch "PGDMP and the rest" "$a_dump"
{ [ "$task_status" = 0 ] && [ "$(stat --format=%a "$a_dump")" = 600 ]; } ||
  fail "a custom-format dump ended $task_status with '$task_output', mode $(stat --format=%a "$a_dump" 2>&1)"
echo "backup:fetch keeps a custom-format dump at mode 0600"

relative_dump="$work_directory/relative_dump"
fetch "PGDMP and the rest" "$(realpath --relative-to="$repository_root/tests/backup" "$relative_dump")" tests/backup
{ [ "$task_status" = 0 ] && [ -s "$relative_dump" ] && [[ $task_output == *"to $relative_dump ("* ]]; } ||
  fail "a relative file ended $task_status with '$task_output'"
echo "backup:fetch writes a relative file and names it absolute"

for inside in inside-the-checkout.dump no-such-dir/inside-the-checkout.dump; do
  fetch "PGDMP and the rest" "$inside" tests/backup
  { [ "$task_status" = 1 ] &&
    [[ $task_output == *"$repository_root/tests/backup/$inside lies inside the repository's checkout; nothing fetched"* ]]; } ||
    fail "a file inside the checkout ended $task_status with '$task_output'"
  [ ! -e "$repository_root/tests/backup/$inside" ] && [ ! -e "$repository_root/$inside" ] ||
    fail "a refused file inside the checkout was written"
  [ ! -s "$work_directory/calls" ] || fail "a refused file inside the checkout still reached the cluster"
done
echo "backup:fetch takes a relative file as the caller's and refuses one inside the checkout before it writes anything"

leads_out="$(realpath --relative-to="$repository_root" "$work_directory")/missing/unwritten_dump"
for unwritable in "$work_directory/missing/" "$work_directory/missing/../unwritten_dump" "$leads_out" ""; do
  fetch "PGDMP and the rest" "$unwritable"
  { [ "$task_status" = 1 ] && [ ! -e "$work_directory/missing" ] && [ ! -e "$work_directory/unwritten_dump" ] &&
    [[ $task_output == *"exists or cannot be created; nothing fetched"* ]]; } ||
    fail "a file named '$unwritable' ended $task_status with '$task_output'"
done
echo "backup:fetch writes nothing for a name that ends in a slash, passes through a missing directory or is empty"
