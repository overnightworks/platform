# shellcheck shell=bash
# Sourced by the scripts under tests/.
fail() { echo "::error::$1"; exit 1; }

# require_ci: a cell that installs into the machine's own HOME starts only in CI, never on an operator's or agent's PC.
require_ci() { [ "${CI:-}" = true ] || fail "$(basename "$0") installs into the machine's own HOME and runs only in CI (CI=true)"; }

# expect_problem <expected text> <description of the change> <judgement command>...: the judgement, run on an input
# changed to break one rule, prints a `problem:` line that holds the text; else the script fails. The command's other
# output is not read.
expect_problem() {
  local expected="$1" description="$2" problems
  shift 2
  problems="$("$@" | grep '^problem: ' || true)"
  grep -qF -- "$expected" <<<"$problems" ||
    fail "the mutant '$description' made the judgement report '${problems:-nothing}', not '$expected'"
  echo "the mutant '$description' is red: ${problems%%$'\n'*}"
}

# expect_breach <name> <text of the error> <command>...: the command, run on an input changed to break one rule, fails and
# prints an `::error::` line that holds the text; else the script fails. A variable set before the call reaches the
# command.
expect_breach() {
  local name="$1" text="$2" output
  shift 2
  if output="$("$@" 2>&1)"; then fail "$name: the check passed"; fi
  [[ $output == *"::error::"*"$text"* ]] || fail "$name: the check printed '$output', which lacks '$text'"
  echo "$name: $text"
}

# mutant <source file> <mutant file> <sed script>: writes the source file changed by the script to the mutant file; it
# fails when the two do not differ, as the cell then proves nothing.
mutant() {
  sed "$3" "$1" >"$2"
  ! cmp -s "$1" "$2" || fail "the mutant $2 equals $1"
}

# require_notifying_entry <target> <mise file>: fails when the file has no [bootstrap.files] entry of that path or the
# entry notifies no service, since the bootstrap then changes the file and never applies it.
require_notifying_entry() {
  [ "$(mise exec -- yq -p toml -oy ".bootstrap.files | has(\"$1\")" "$2")" = true ] || fail "$2 declares no file at $1"
  [ "$(mise exec -- yq -p toml -oy ".bootstrap.files[\"$1\"].notify | length" "$2")" -gt 0 ] ||
    fail "the entry for $1 notifies no service"
}

# declared_notifying_target_of <source> <mise file>: sets declared_target to the path the file's [bootstrap.files] entry
# with that source installs, else fails, and requires that the entry notifies a service. It sets a variable and prints
# nothing, so that the failure is not captured.
declared_notifying_target_of() {
  declared_target="$(mise exec -- yq -p toml -oy ".bootstrap.files | to_entries | .[] | select(.value.source == \"$1\") | .key" "$2")"
  [ -n "$declared_target" ] || fail "$2 declares no file with the source $1"
  require_notifying_entry "$declared_target" "$2"
}

# keep_mise_directories: mise keeps its tools, trust, state and cache where they are, whichever HOME or XDG directory the
# cell replaces next; call it before the replacement. It exports the four directories and lists them as
# mise_dirs=(NAME=value ...) for a cell that runs a command under `env -i`.
keep_mise_directories() {
  export MISE_DATA_DIR="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}"
  export MISE_STATE_DIR="${MISE_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/mise}"
  export MISE_CACHE_DIR="${MISE_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/mise}"
  export MISE_CONFIG_DIR="${MISE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/mise}"
  mise_dirs=("MISE_DATA_DIR=${MISE_DATA_DIR}" "MISE_STATE_DIR=${MISE_STATE_DIR}" "MISE_CACHE_DIR=${MISE_CACHE_DIR}"
    "MISE_CONFIG_DIR=${MISE_CONFIG_DIR}")
}

# until_true <seconds> <description> <command>...: the command passes within the time, tried every 5 seconds.
until_true() {
  local deadline=$((SECONDS + $1)) description="$2"
  shift 2
  until "$@"; do
    [ "$SECONDS" -lt "$deadline" ] || fail "within the time: $description"
    sleep 5
  done
}

# seconds_of_timespan <systemd time span>: the whole seconds `systemd-analyze timespan` reads it as.
seconds_of_timespan() { systemd-analyze timespan "$1" | awk '/^ *[^ ]+s: /{ print int($2 / 1000000) }'; }

# elapse_times_of <calendar> <count>: sets elapse_times to the epoch seconds of the calendar's next elapses, that many of
# them, else fails. It sets a variable and prints nothing, so that the failure is not captured.
elapse_times_of() {
  local elapses line
  elapses="$(systemd-analyze calendar --iterations="$2" "$1")" || fail "systemd-analyze does not parse the calendar '$1'"
  mapfile -t elapse_times < <(sed -n 's/^ *Next elapse: //p; s/^ *Iteration #[0-9]*: //p' <<<"$elapses" | while read -r line; do date -d "$line" +%s; done)
  [ "${#elapse_times[@]}" = "$2" ] || fail "the calendar '$1' yields ${#elapse_times[@]} elapses, not $2"
}

# A cell's exit trap deletes its objects with delete_object, which attempts every deletion and names the one that fails;
# end_deletions then keeps the cell's own failure status and else fails when a deletion did.
deletion_failures=0
delete_object() {
  if ! kubectl "$@"; then
    echo "::error::the deletion 'kubectl $*' failed"
    deletion_failures=$((deletion_failures + 1))
  fi
}
end_deletions() {
  local cell_status="$1"
  if [ "$cell_status" -ne 0 ]; then
    exit "$cell_status"
  fi
  if [ "$deletion_failures" -ne 0 ]; then
    exit 1
  fi
}
