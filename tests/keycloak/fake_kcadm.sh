# shellcheck shell=bash
# Sourced by the cells that drive a realm command through `mise run` against a fake kubectl: the caller sources
# tests/failure.sh, sets work_directory and exports FAKE_ANSWERS and, per run, FAKE_STATE.

# install_fake_kcadm <bin directory>: writes the fake kubectl there and puts the directory first on PATH. The fake
# answers kcadm's sign-in and the removal of its file itself (FAKE_STATE/signed-in and config-removed), refuses a
# secret in any argument and a kcadm call without the sign-in file, and takes every other call to the file
# FAKE_ANSWERS, which defines `answer <kubectl argument>...`: it prints its answer, ends the call itself to fail it, or
# returns 1 for a call it does not know; it finds the kcadm arguments as kcadm_arguments (empty for any other call).
install_fake_kcadm() {
  local fake_bin="$1"
  mkdir "$fake_bin"
  cat >"$fake_bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
arguments=("$@")
for argument in "${arguments[@]}"; do
  [ "$argument" != --secret ] || { echo "fake kubectl: a secret in the arguments" >&2; exit 1; }
done
case " ${arguments[*]} " in
  *" rm -f -- "*) touch "$FAKE_STATE/config-removed"; exit 0 ;;
  *" bash -c "*"config credentials"*) touch "$FAKE_STATE/signed-in"; exit 0 ;;
esac
kcadm_arguments=""
for index in "${!arguments[@]}"; do
  if [ "${arguments[$index]}" = /opt/keycloak/bin/kcadm.sh ]; then
    [ "${arguments[-2]}" = --config ] || { echo "fake kubectl: a call without the sign-in file" >&2; exit 1; }
    kcadm_arguments="${arguments[*]:$((index + 1)):$((${#arguments[@]} - index - 3))}"
    break
  fi
done
# shellcheck source=/dev/null
source "$FAKE_ANSWERS"
answer "$@" || { echo "fake kubectl: unexpected $*" >&2; exit 1; }
FAKE
  chmod +x "$fake_bin/kubectl"
  # mise puts its own kubectl before PATH and a task falls back to the PC's kubeconfig, so neither may be reachable.
  export PATH="$fake_bin:$PATH" MISE_DISABLE_TOOLS=kubectl,gh KUBECONFIG=/nonexistent
  [ "$(command -v kubectl)" = "$fake_bin/kubectl" ] || fail "kubectl on PATH is not the fake"
}
