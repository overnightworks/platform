#!/usr/bin/env bash
# Drive the task `mise run backup:fetch` against a fake kubectl, for the outcomes the cluster cannot arrange. While the
# dump is copied only <file>.partial exists, at mode 0600, and <file> bears the dump only once it is whole and on the
# disk: HUP, INT and TERM to the task's process group, a typed Ctrl-C and a closed terminal end it at once with no file
# under either name and the fetch Pod's deletion asked once, a signal right after the rename says that <file> holds the
# whole dump, one after something else removed the partial file claims none, and a dump that is none, a copy or a flush
# that fails leaves no file. A Pod that cannot be deleted is named and the task still ends. A file or <file>.partial
# that exists is refused before any call and stays, and a <file> that appears during the run is kept. A relative file is
# the caller's, and one inside the checkout is refused before any call and before any file is made; a name that ends in
# a slash, passes through a missing directory, even one that leads out of the checkout, or is empty writes nothing and
# is not called one inside the checkout.
# Usage: mise exec -- tests/backup/backup_fetch_leaves_a_whole_dump_or_no_file_however_it_ends.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "$repository_root/tests/failure.sh"
# shellcheck source=../litellm/own_session.sh
source "$repository_root/tests/litellm/own_session.sh"
work_directory="$(realpath "$(mktemp -d)")"
run_pid=""
# A failed case may leave the last run's session behind.
trap '[ -z "$run_pid" ] || end_session "$run_pid"; rm -rf "$work_directory"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
fake_bin="$work_directory/bin"
mkdir "$fake_bin"

# The fake answers what the task reads and records every call in FAKE_STATE. FAKE_DUMP is what the restic container
# prints for the file the snapshot holds; FAKE_HOLD stands still while the Pod is awaited (await) or once a part of the
# dump is copied (copy), longer than any case waits for the task to end; FAKE_COPY=fails ends the copy with an error;
# FAKE_DELETE makes the Pod's deletion fail or hang; FAKE_TERMED makes the deletion send the task's group the TERM that
# only a deletion outside that group survives, as kubectl takes an ignored TERM again.
{
  printf '#!/usr/bin/env bash\nset -euo pipefail\n'
  declare -f go_tool_terms
  cat <<'FAKE'
echo "$*" >>"$FAKE_STATE/calls"
hold() { echo "$1" >"$FAKE_STATE/ready"; exec sleep 120; }
case "$*" in
  *"get cronjob restore-test"*)
    printf '%s' '{"spec":{"jobTemplate":{"spec":{"template":{"spec":{"volumes":[{"name":"restore"}],"initContainers":[{"image":"restic","securityContext":{}}]}}}}}}' ;;
  *"create --filename -"*) cat >/dev/null ;;
  *"get pod"*)
    [ "$FAKE_HOLD" != await ] || hold await
    printf Running ;;
  *" exec "*)
    printf '%s' "$FAKE_DUMP"
    [ "$FAKE_HOLD" != copy ] || hold copy
    [ "$FAKE_COPY" != fails ] ;;
  *"delete pod"*)
    [ -z "$FAKE_TERMED" ] || go_tool_terms "$(cat "$FAKE_STATE/run")"
    [ ! -e "$FAKE_FILE.partial" ] || echo "the partial file is there at the deletion" >>"$FAKE_STATE/calls"
    case "$FAKE_DELETE" in
      fails) exit 1 ;;
      hangs) exec sleep 120 ;;
    esac
    echo deleted >>"$FAKE_STATE/calls" ;;
  *) echo "fake kubectl: unexpected $*" >&2; exit 1 ;;
esac
FAKE
} >"$fake_bin/kubectl"
# The stand-ins record the flush and the rename. FAKE_SYNC=fails fails the flush; FAKE_MV=appears makes the final file
# before the rename, FAKE_MV=holds stands still right after it.
cat >"$fake_bin/sync" <<'FAKE'
#!/usr/bin/env bash
echo "sync $*" >>"$FAKE_STATE/calls"
[ "$FAKE_SYNC" != fails ] || exit 1
exec "$REAL_SYNC" "$@"
FAKE
cat >"$fake_bin/mv" <<'FAKE'
#!/usr/bin/env bash
echo "mv $*" >>"$FAKE_STATE/calls"
[ "$FAKE_MV" != appears ] || echo another >"$FAKE_FILE"
"$REAL_MV" "$@" || exit
[ "$FAKE_MV" != holds ] || { echo renamed >"$FAKE_STATE/ready"; exec sleep 120; }
FAKE
chmod +x "$fake_bin/kubectl" "$fake_bin/sync" "$fake_bin/mv"
REAL_SYNC="$(command -v sync)" REAL_MV="$(command -v mv)"
# mise puts its own kubectl before PATH and a task falls back to the PC's kubeconfig, so neither may be reachable.
export REAL_SYNC REAL_MV PATH="$fake_bin:$PATH" MISE_DISABLE_TOOLS=kubectl,gh KUBECONFIG=/nonexistent
[ "$(command -v kubectl)" = "$fake_bin/kubectl" ] || fail "kubectl on PATH is not the fake"

# new_case <name>: sets case_name, FAKE_STATE, FAKE_FILE (a path with no file) and output_file, and a dump that the
# fakes hand over with nothing failing.
case_name="" output_file="" status=0
new_case() {
  case_name="$1"
  export FAKE_STATE="$work_directory/${1//[^A-Za-z0-9]/-}" FAKE_DUMP="PGDMP and the rest" FAKE_HOLD="" FAKE_COPY=""
  export FAKE_DELETE="" FAKE_TERMED="" FAKE_SYNC="" FAKE_MV=""
  mkdir "$FAKE_STATE"
  : >"$FAKE_STATE/calls"
  export FAKE_FILE="$FAKE_STATE/dump"
  output_file="$FAKE_STATE/output"
}
# fetch [<file as the caller names it> [<caller's directory in the repository>]]: runs the task to its end.
fetch() {
  status=0
  (cd "$repository_root/${2:-.}" && mise run backup:fetch somewhere "${1-$FAKE_FILE}") >"$output_file" 2>&1 || status=$?
}
# start: runs the task in a session of its own and returns once a fake holds it.
start() {
  (cd "$repository_root" && exec "${in_own_session[@]}" mise run backup:fetch somewhere "$FAKE_FILE") \
    >"$output_file" 2>&1 &
  run_pid=$!
  echo "$run_pid" >"$FAKE_STATE/run"
  wait_for_file "$FAKE_STATE/ready" "$run_pid" || { show_output; fail "$case_name: the task never stood still"; }
}
# finish: waits for every process of the started run and sets status.
finish() {
  wait_for_session "$run_pid" || { show_output; fail "$case_name: the task did not end at once"; }
  status=0
  wait "$run_pid" || status=$?
  run_pid=""
}
show_output() { sed 's/^/  /' "$output_file" >&2; }
ended() { [ "$status" = "$1" ] || { show_output; fail "$case_name: ended $status, not $1"; }; }
says() { grep -qF -- "$1" "$output_file" || { show_output; fail "$case_name: does not say '$1'"; }; }
# says_only <words>: says them, and the task prints no other line.
says_only() {
  says "$1"
  [ "$(grep -o 'backup:fetch: ' "$output_file" | wc -l)" = 1 ] || { show_output; fail "$case_name: says more than '$1'"; }
}
no_file() {
  [ ! -e "$FAKE_FILE" ] || { show_output; fail "$case_name: left a file under the final name"; }
  [ ! -e "$FAKE_FILE.partial" ] || { show_output; fail "$case_name: left the partial file"; }
}
whole_dump() {
  [ "$(cat "$FAKE_FILE")" = "$FAKE_DUMP" ] && [ "$(stat --format=%a "$FAKE_FILE")" = 600 ] &&
    [ ! -e "$FAKE_FILE.partial" ] || { show_output; fail "$case_name: <file> is not the whole dump at mode 0600"; }
}
# asked_once: the Pod's deletion was asked once, with the partial file gone by then.
asked_once() {
  [ "$(grep -c 'delete pod' "$FAKE_STATE/calls")" = 1 ] || { show_output; fail "$case_name: the deletion was not asked once"; }
  ! grep -qF "the partial file is there" "$FAKE_STATE/calls" ||
    { show_output; fail "$case_name: the Pod was deleted before the partial file"; }
}
# stands_in_the_copy: <file> does not exist yet and <file>.partial does, at mode 0600.
stands_in_the_copy() {
  [ ! -e "$FAKE_FILE" ] || fail "$case_name: <file> exists while the dump is copied"
  [ "$(stat --format=%a "$FAKE_FILE.partial" 2>&1)" = 600 ] || fail "$case_name: no <file>.partial at mode 0600"
}

for signal_end in "${signal_ends[@]}"; do
  [[ $signal_end == group:* ]] || continue
  IFS=: read -r _ signal_name _ <<<"$signal_end"
  new_case "copy $signal_end"
  FAKE_HOLD=copy
  [ "$signal_name" != TERM ] || FAKE_TERMED=yes
  start
  stands_in_the_copy
  end_by_signal "$signal_end" "$run_pid"
  finish
  ended "${signal_status[$signal_name]}"
  no_file
  asked_once
  grep -qxF deleted "$FAKE_STATE/calls" || { show_output; fail "$case_name: the Pod's deletion did not get through"; }
  says_only "backup:fetch: interrupted; nothing fetched"
done
echo "HUP, INT and TERM to the group, twice, during the copy leave no file and ask the Pod's deletion once"

for terminal_end in close:129 interrupt:130; do
  IFS=: read -r action expected <<<"$terminal_end"
  new_case "copy, terminal $action"
  FAKE_HOLD=copy
  status=0
  (cd "$repository_root" &&
    in_terminal "$action" "$FAKE_STATE/ready" "$output_file" mise run backup:fetch somewhere "$FAKE_FILE") || status=$?
  ended "$expected"
  no_file
  asked_once
  [ "$action" = close ] || says_only "backup:fetch: interrupted; nothing fetched"
done
echo "a closed terminal and a typed Ctrl-C during the copy leave no file and ask the Pod's deletion once"

new_case "TERM while the Pod is awaited"
FAKE_HOLD=await
start
kill -TERM -- "-$run_pid"
finish
ended 143
no_file
asked_once
says_only "backup:fetch: interrupted; nothing fetched"
echo "a signal while the Pod is awaited leaves no file and asks the Pod's deletion once"

new_case "HUP right after the rename"
FAKE_MV=holds
start
kill -HUP -- "-$run_pid"
finish
ended 129
whole_dump
asked_once
says_only "backup:fetch: interrupted; $FAKE_FILE holds the whole dump"
echo "a signal right after the rename says that <file> holds the whole dump"

new_case "TERM once the partial file is removed by something else"
FAKE_HOLD=copy
start
rm "$FAKE_FILE.partial"
kill -TERM -- "-$run_pid"
finish
ended 143
no_file
asked_once
says_only "backup:fetch: interrupted; nothing fetched"
echo "a signal after something else removed the partial file claims no dump"

new_case "a whole dump"
fetch
ended 0
whole_dump
asked_once
says "wrote the latest dump of somewhere to $FAKE_FILE (18 bytes, mode 0600)"
[ "$(grep -E '^(sync|mv) ' "$FAKE_STATE/calls" | cut -d' ' -f1 | tr '\n' ' ')" = "sync mv " ] &&
  grep -qxF "sync -- $FAKE_FILE.partial" "$FAKE_STATE/calls" ||
  fail "$case_name: the partial file is not flushed before the rename"
echo "a whole dump is flushed, then named <file>, at mode 0600"

for failure in \
  'no custom-format dump|FAKE_DUMP=SQLite format 3|<file> holds no custom-format dump; it is deleted' \
  'a copy that fails|FAKE_COPY=fails|the dump could not be copied out of the pod' \
  'a flush that fails|FAKE_SYNC=fails|<file>.partial cannot be flushed to the disk; nothing fetched'; do
  IFS='|' read -r name setting words <<<"$failure"
  new_case "$name"
  export "${setting?}"
  fetch
  ended 1
  no_file
  asked_once
  says "${words//<file>/$FAKE_FILE}"
done
echo "a file that holds no dump, a copy and a flush that fail end with 1 and leave no file"

pod_left='the fetch pod backup-fetch-[0-9a-f]* in somewhere could not be deleted; it ends by itself an hour after its start'
new_case "a Pod that cannot be deleted"
FAKE_COPY=fails FAKE_DELETE=fails
fetch
ended 1
no_file
asked_once
grep -q "$pod_left" "$output_file" || { show_output; fail "$case_name: the Pod is not named"; }
new_case "a deletion that hangs"
FAKE_DELETE=hangs
SECONDS=0
fetch
[ "$SECONDS" -lt 60 ] || fail "$case_name: the task waited $SECONDS seconds for it"
ended 0
whole_dump
asked_once
grep -q "$pod_left" "$output_file" || { show_output; fail "$case_name: the Pod is not named"; }
echo "a Pod that cannot be deleted, or whose deletion hangs, is named and leaves the run's outcome as it is"

for existing in "" .partial; do
  new_case "an existing <file>$existing"
  echo kept >"$FAKE_FILE$existing"
  fetch
  ended 1
  says "$FAKE_FILE$existing exists; nothing fetched"
  [ ! -s "$FAKE_STATE/calls" ] || fail "$case_name: still reached the cluster"
  [ "$(cat "$FAKE_FILE$existing")" = kept ] && [ "$(ls "$FAKE_STATE" | grep -c '^dump')" = 1 ] ||
    fail "$case_name: it was changed, or another file was made beside it"
done
new_case "<file> appears during the run"
FAKE_MV=appears
fetch
ended 1
says "$FAKE_FILE appeared during the run and is not replaced; nothing fetched"
[ "$(cat "$FAKE_FILE")" = another ] && [ ! -e "$FAKE_FILE.partial" ] ||
  { show_output; fail "$case_name: it is replaced or deleted, or the partial file is left"; }
asked_once
echo "a file that exists is refused before any call, and one that appears during the run is kept"

new_case "a relative file"
fetch "$(realpath --relative-to="$repository_root/tests/backup" "$FAKE_FILE")" tests/backup
ended 0
whole_dump
says "to $FAKE_FILE ("
echo "backup:fetch writes a relative file and names it absolute"

for inside in inside-the-checkout.dump no-such-dir/inside-the-checkout.dump; do
  new_case "$inside"
  fetch "$inside" tests/backup
  ended 1
  says "$repository_root/tests/backup/$inside lies inside the repository's checkout; nothing fetched"
  [ ! -e "$repository_root/tests/backup/$inside" ] && [ ! -e "$repository_root/$inside" ] &&
    [ ! -e "$repository_root/tests/backup/$inside.partial" ] || fail "a refused file inside the checkout was written"
  [ ! -s "$FAKE_STATE/calls" ] || fail "a refused file inside the checkout still reached the cluster"
done
echo "backup:fetch takes a relative file as the caller's and refuses one inside the checkout before it writes anything"

leads_out="$(realpath --relative-to="$repository_root" "$work_directory")/missing/unwritten_dump"
number=0
for unwritable in "$work_directory/missing/" "$work_directory/missing/../unwritten_dump" "$leads_out" ""; do
  new_case "unwritable $((number += 1))"
  fetch "$unwritable"
  ended 1
  [ ! -e "$work_directory/missing" ] && [ ! -e "$work_directory/unwritten_dump" ] &&
    [ ! -e "$repository_root/.partial" ] || fail "a file named '$unwritable' was written"
  says "exists or cannot be created; nothing fetched"
done
echo "backup:fetch writes nothing for a name that ends in a slash, passes through a missing directory or is empty"
