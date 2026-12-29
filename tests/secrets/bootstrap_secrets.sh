#!/usr/bin/env bash
# Drive `mise run bootstrap:secrets` against a fake kubectl and curl on PATH, on throwaway key files.
# For a GitRepository whose first reconcile requests are handled with Ready=False, the task observes its whole first
# minute before it prints the deploy key block, so a request that turns Ready within the minute prints none, and one that
# never does prints it only after the reads that sufficed for the first.
# The Secret sops-age follows the key file: a missing one is created, one with the file's keys is kept, a file with more
# keys replaces it, and a file that lacks a key the Secret holds, or holds none, changes nothing. Every run that ends well
# saw the Kustomization Ready after a reconcile it asked for itself. No private key is printed or put in an argument. A
# refusal names each key by its recipient's start and end, and no run prints the whole hybrid recipient.
# Usage: mise exec -- tests/secrets/bootstrap_secrets.sh
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
umask 077
work_directory="$(mktemp -d)"
trap 'rm -rf "${work_directory}"' EXIT
fake_bin="${work_directory}/bin"
mkdir "${fake_bin}"

# The state the fake kubectl keeps for the task: the content of the Secret sops-age's key file (none: no Secret), the
# writes of that Secret, the last requested token of each object and the count of the source's status reads.
cat >"${fake_bin}/kubectl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
arguments="$*"
echo "${arguments}" >>"${FAKE_STATE}/arguments"
read_count() { cat "${FAKE_STATE}/reads" 2>/dev/null || echo 0; }
manifest_of() {
  printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: sops-age\ndata:\n  age.agekey: %s\n' \
    "$(base64 --wrap=0 <"$1")"
}
case "${arguments}" in
  *"get secret sops-age"*)
    [ -z "${FAKE_UNREADABLE-}" ] || { echo "fake kubectl: the API server refused" >&2; exit 1; }
    case "${arguments}" in
      *"--output name"*) [ ! -e "${FAKE_STATE}/secret" ] || echo secret/sops-age ;;
      *"--output yaml"*) manifest_of "${FAKE_STATE}/secret" ;;
      *) echo "fake kubectl: unexpected ${arguments}" >&2; exit 1 ;;
    esac ;;
  *"create secret generic sops-age"*)
    key_file="${arguments#*--from-file=age.agekey=}" && key_file="${key_file%% *}"
    case "${arguments}" in
      *--dry-run=client*) manifest_of "${key_file}" ;;
      *)
        [ ! -e "${FAKE_STATE}/secret" ] || { echo "fake kubectl: AlreadyExists" >&2; exit 1; }
        cp "${key_file}" "${FAKE_STATE}/secret"
        echo created >>"${FAKE_STATE}/writes" ;;
    esac ;;
  *replace*)
    [ -e "${FAKE_STATE}/secret" ] || { echo "fake kubectl: NotFound" >&2; exit 1; }
    sed -n 's/^  age.agekey: //p' | base64 --decode >"${FAKE_STATE}/secret"
    echo replaced >>"${FAKE_STATE}/writes" ;;
  *"get secret"*"--ignore-not-found"*) echo "secret/kept" ;;
  *"get secret"*"--output yaml"*)
    printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: platform-secrets\ndata:\n  known_hosts: %s\n' \
      "$(printf 'github.com ssh-ed25519 FAKEBLOB' | base64 --wrap=0)" ;;
  *annotate*)
    object="${arguments#*annotate --overwrite }" && object="${object%%/*}"
    printf '%s' "${arguments##*=}" >"${FAKE_STATE}/token-${object}" ;;
  *"get kustomization/"*lastHandledReconcileAt*)
    case "${FAKE_KUSTOMIZATION}" in
      ready) echo "$(cat "${FAKE_STATE}/token-kustomization") True" ;;
      failing) echo "$(cat "${FAKE_STATE}/token-kustomization") False" ;;
      old-ready) echo "an-earlier-request True" ;;
    esac ;;
  *lastHandledReconcileAt*)
    reads=$(($(read_count) + 1))
    echo "${reads}" >"${FAKE_STATE}/reads"
    if [ "${FAKE_READY_AT_READ}" -gt 0 ] && [ "${reads}" -ge "${FAKE_READY_AT_READ}" ]; then
      echo "$(cat "${FAKE_STATE}/token-gitrepository") True"
    else
      echo "$(cat "${FAKE_STATE}/token-gitrepository") False"
    fi ;;
  *identity*)
    echo "$(read_count)" >"${FAKE_STATE}/reads-at-key"
    printf 'ssh-ed25519 FAKEKEY' | base64 --wrap=0 ;;
  *artifact.revision*) echo main@sha1:fake ;;
  *lastAppliedRevision*) echo main@sha1:fake ;;
  *"Ready\")].message"*) echo "fake not ready" ;;
  *" wait "*) ;;
  *) echo "fake kubectl: unexpected ${arguments}" >&2; exit 1 ;;
esac
FAKE
cat >"${fake_bin}/curl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
# As curl does, read the configuration given on stdin first: a caller that pipes it in fails when its reader is gone.
case " $* " in *" --config - "*) cat >/dev/null ;; esac
echo '{"ssh_keys":["ssh-ed25519 FAKEBLOB"]}'
FAKE
chmod +x "${fake_bin}/kubectl" "${fake_bin}/curl"

# The key files a run reads or the Secret holds: one classic key, one hybrid key, both, and two without any key.
keys="${work_directory}/keys"
mkdir "${keys}"
age-keygen -o "${keys}/classic" 2>/dev/null
age-keygen -pq -o "${keys}/hybrid" 2>/dev/null
cat "${keys}/classic" "${keys}/hybrid" >"${keys}/both"
: >"${keys}/empty"
grep '^#' "${keys}/classic" >"${keys}/comments-only"
echo "no age key" >"${keys}/garbage"
hybrid_recipient="$(age-keygen -y "${keys}/hybrid")"

# The task's clock is bash's SECONDS, so a sleep that advances it keeps the run instant.
sleep() { SECONDS=$((SECONDS + ${1%.*})); }
export -f sleep
# mise puts its own kubectl before PATH, so the task must not load it.
export PATH="${fake_bin}:${PATH}" MISE_DISABLE_TOOLS=kubectl

# run_task <case> <Secret's key file or none> <key file> [<read at which the source turns Ready, 0: never> [<Kustomization:
# ready|failing|old-ready>]]: sets status, output_file, reads_at_key and writes.
run_task() {
  case_name="$1"
  export FAKE_STATE="${work_directory}/state-$1" FAKE_READY_AT_READ="${4:-1}" FAKE_KUSTOMIZATION="${5:-ready}"
  mkdir "${FAKE_STATE}"
  [ "$2" = none ] || cp "${keys}/$2" "${FAKE_STATE}/secret"
  export SOPS_AGE_KEY_FILE="${keys}/$3"
  output_file="${work_directory}/output-$1"
  status=0
  (cd "${repository_root}" && mise run bootstrap:secrets </dev/null) >"${output_file}" 2>&1 || status=$?
  reads_at_key="$(cat "${FAKE_STATE}/reads-at-key" 2>/dev/null || echo none)"
  writes="$(cat "${FAKE_STATE}/writes" 2>/dev/null || echo none)"
  ! grep --quiet --fixed-strings AGE-SECRET-KEY- "${output_file}" "${FAKE_STATE}/arguments" 2>/dev/null ||
    case_fail "a private key is in the output or an argument"
  ! grep --quiet --fixed-strings "${hybrid_recipient}" "${output_file}" || case_fail "the whole hybrid recipient is printed"
}
case_fail() { echo "bootstrap:secrets test: ${case_name}: $1" >&2; sed 's/^/  /' "${output_file}" >&2; exit 1; }
says() { grep --quiet --fixed-strings -- "$1" "${output_file}" || case_fail "the output lacks '$1'"; }
# names_key <key>: the output holds the start and the end of the key's recipient.
names_key() {
  local recipient
  recipient="$(age-keygen -y "${keys}/$1")"
  says "${recipient:0:12}"
  says "${recipient: -6}"
}

ready_at_read=5
run_task late-source classic classic "${ready_at_read}"
[ "${status}" = 0 ] || case_fail "a handled failure followed by Ready within the minute exited ${status}"
[ "${reads_at_key}" = none ] || case_fail "a handled failure followed by Ready within the minute fetched the deploy key"
if grep --quiet 'Key:   ' "${output_file}"; then case_fail "a handled failure followed by Ready within the minute printed the key block"; fi
says 'GitRepository platform-secrets Ready at'
# The operator reads only the task he ran, so the subtasks it calls print nothing on success.
if grep --quiet --invert-match '^bootstrap:secrets: ' "${output_file}"; then case_fail "a line came from another task"; fi

run_task no-source classic classic 0
[ "${status}" != 0 ] || case_fail "a source that never turns Ready exited 0"
says 'Key:   ssh-ed25519 FAKEKEY'
[ "${reads_at_key}" -ge "${ready_at_read}" ] ||
  case_fail "the key block came after ${reads_at_key} reads, before the ${ready_at_read} that sufficed for a Ready source"

# The Secret follows the key file: <case>:<Secret>:<key file>:<writes>.
for row in missing-classic:none:classic:created missing-both:none:both:created kept:classic:classic:none \
  kept-both:both:both:none replaced:classic:both:replaced; do
  IFS=: read -r name held file written <<<"${row}"
  run_task "${name}" "${held}" "${file}"
  [ "${status}" = 0 ] || case_fail "exited ${status}"
  [ "${writes}" = "${written}" ] || case_fail "the Secret's writes are ${writes}, not ${written}"
  cmp --silent "${keys}/${file}" "${FAKE_STATE}/secret" || case_fail "the Secret does not hold the key file's keys"
  [ -e "${FAKE_STATE}/token-kustomization" ] || case_fail "no reconcile of the Kustomization was asked for"
  says 'Kustomization platform-secrets Ready at'
  if grep --quiet --invert-match '^bootstrap:secrets: ' "${output_file}"; then case_fail "a line came from another task"; fi
  echo "${name}: the Secret's writes are ${written} and the Kustomization is Ready after this run's reconcile"
done

# A file that lacks a key the Secret holds is refused, naming the keys and both ways out.
for row in lacks-the-classic:both:hybrid:classic lacks-the-hybrid:both:classic:hybrid lacks-another:classic:hybrid:classic; do
  IFS=: read -r name held file missing <<<"${row}"
  run_task "${name}" "${held}" "${file}"
  [ "${status}" != 0 ] || case_fail "exited 0"
  [ "${writes}" = none ] || case_fail "the Secret was ${writes}"
  names_key "${missing}"
  says " lacks $(age-keygen -y "${keys}/${missing}" | head -c 12)"
  if [ "${held}" = both ]; then names_key classic; names_key hybrid; fi
  says 'put the missing key back into'
  says 'delete secret sops-age'
  echo "${name}: refused, naming the keys, and nothing written"
done

# A Secret that cannot be read or holds no key, and a key file without any key, stop the task: <case>:<Secret>:<key file>.
for row in unreadable:classic:both unreadable-without-secret:none:both garbage-secret:garbage:both \
  empty-file:none:empty comments-only-file:none:comments-only no-key-file-with-secret:classic:empty \
  garbage-file:classic:garbage; do
  IFS=: read -r name held file <<<"${row}"
  [ "${name%%-*}" != unreadable ] || export FAKE_UNREADABLE=yes
  run_task "${name}" "${held}" "${file}"
  unset FAKE_UNREADABLE
  [ "${status}" != 0 ] || case_fail "exited 0"
  [ "${writes}" = none ] || case_fail "the Secret was ${writes}"
  echo "${name}: stopped with nothing written"
done

# Ready must come from a reconcile this run asked for, so an interrupted run is caught by the next.
for kustomization in failing old-ready; do
  run_task "kustomization-${kustomization}" both both 1 "${kustomization}"
  [ "${status}" != 0 ] || case_fail "exited 0 with the Kustomization ${kustomization}"
  says 'Kustomization platform-secrets not Ready'
  echo "kustomization-${kustomization}: a kept Secret is no proof"
done
echo "bootstrap:secrets test: held"
