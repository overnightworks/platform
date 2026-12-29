# shellcheck shell=bash
# Sourced by the cells that prove a daily check's user units, after tests/failure.sh and from the repository's root. The
# units are read from mise.toml, so no value chosen there is restated: the timer is the one that starts the one service
# that runs the task, its calendar parses, it is persistent, and the service is a oneshot that no apply starts nor
# enables, so a run that ends 1 is a failed unit; the fresh machine's guard reads the same timer.
export PATH="$HOME/.local/bin:$PATH"
command -v systemd-analyze >/dev/null || apt-get install --yes --no-install-recommends systemd >/dev/null
units=.bootstrap.linux.systemd.units
unit_value() { mise exec -- yq -p toml -oy "${units}[\"$1\"].$2 // \"\"" mise.toml; }

# expect_daily_unit <task> <document that names the timer>: judges the units that run `mise run <task>` daily, and sets
# service and timer to their names.
expect_daily_unit() {
  local task="$1" document="$2" calendar exec_dir
  service="$(mise exec -- yq -p toml -oy "$units | to_entries | .[] | select((.value.exec_start // \"\") | test(\"mise run $task\$\")) | .key" mise.toml)"
  [ "$(wc -l <<<"$service")" = 1 ] && [ -n "$service" ] || fail "mise.toml declares not exactly one service that runs $task: '$service'"
  timer="$(mise exec -- yq -p toml -oy "$units | to_entries | .[] | select(.value.unit == \"$service\") | .key" mise.toml)"
  [ "$(wc -l <<<"$timer")" = 1 ] && [ -n "$timer" ] || fail "mise.toml declares not exactly one timer for the service $service: '$timer'"

  calendar="$(unit_value "$timer" on_calendar)"
  [ -n "$calendar" ] || fail "the timer $timer sets no on_calendar"
  systemd-analyze calendar "$calendar" >/dev/null || fail "systemd-analyze does not parse the calendar '$calendar'"
  [ "$(unit_value "$timer" persistent)" = true ] || fail "the timer $timer is not persistent, so a day the PC missed is not run"
  [ "$(unit_value "$service" type)" = oneshot ] || fail "the service $service is no oneshot, so a run that ends 1 is not a failed unit"
  [ "$(mise exec -- yq -p toml -oy "${units}[\"$service\"].start" mise.toml)" = false ] || fail "an apply starts the service $service"
  [ "$(mise exec -- yq -p toml -oy "${units}[\"$service\"].wanted_by | length" mise.toml)" = 0 ] || fail "the service $service is wanted by a target, so a boot runs it"
  exec_dir="$(dirname "$(unit_value "$service" exec_start)")"
  exec_dir="${exec_dir/#\~/%h}"
  case ":$(unit_value "$service" environment.PATH):" in *":$exec_dir:"*) ;; *) fail "the service $service's PATH lacks the directory of its exec_start, $exec_dir" ;; esac
  [ -n "$(unit_value "$service" working_directory)" ] || fail "the service $service sets no working_directory"
  grep -q "$timer" "$document" || fail "$document does not name the timer $timer"
  grep -q "for timer in .*\b$timer\b" .github/workflows/fresh-machine.yml || fail "fresh-machine.yml's guard does not read the timer $timer"
  echo "the timer $timer starts $service at '$calendar', persistent, and a failed run is a failed unit"
}
