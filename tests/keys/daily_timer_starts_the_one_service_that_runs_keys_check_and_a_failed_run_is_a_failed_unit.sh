#!/usr/bin/env bash
# Spec: OPS-64, OPS-65: the unit that runs `mise run keys:check` and the timer that starts it, read from mise.toml, so no
# value chosen there is restated here: the timer is the one that starts that one service, its calendar parses, it is
# persistent, and the service is a oneshot that no apply starts nor enables, so a run that ends 1 is a failed unit; the
# fresh machine's guard reads the same timer.
# Usage: tests/keys/daily_timer_starts_the_one_service_that_runs_keys_check_and_a_failed_run_is_a_failed_unit.sh
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
command -v systemd-analyze >/dev/null || apt-get install --yes --no-install-recommends systemd >/dev/null
units=.bootstrap.linux.systemd.units
unit_value() { mise exec -- yq -p toml -oy "${units}[\"$1\"].$2 // \"\"" mise.toml; }

service="$(mise exec -- yq -p toml -oy "$units | to_entries | .[] | select((.value.exec_start // \"\") | test(\"mise run keys:check\$\")) | .key" mise.toml)"
[ "$(wc -l <<<"$service")" = 1 ] && [ -n "$service" ] || fail "mise.toml declares not exactly one service that runs keys:check: '$service'"
timer="$(mise exec -- yq -p toml -oy "$units | to_entries | .[] | select(.value.unit == \"$service\") | .key" mise.toml)"
[ "$(wc -l <<<"$timer")" = 1 ] && [ -n "$timer" ] || fail "mise.toml declares not exactly one timer for the service $service: '$timer'"

calendar="$(unit_value "$timer" on_calendar)"
[ -n "$calendar" ] || fail "the timer $timer sets no on_calendar"
systemd-analyze calendar "$calendar" >/dev/null || fail "systemd-analyze does not parse the calendar '$calendar'"
[ "$(unit_value "$timer" persistent)" = true ] || fail "the timer $timer is not persistent, so a day the PC missed is not run"
[ "$(unit_value "$service" type)" = oneshot ] || fail "the service $service is no oneshot, so a run that ends 1 is not a failed unit"
[ "$(mise exec -- yq -p toml -oy "${units}[\"$service\"].start" mise.toml)" = false ] || fail "an apply starts the service $service"
[ "$(mise exec -- yq -p toml -oy ".bootstrap.linux.systemd.units[\"$service\"].wanted_by | length" mise.toml)" = 0 ] || fail "the service $service is wanted by a target, so a boot runs it"
exec_dir="$(dirname "$(unit_value "$service" exec_start)")"
exec_dir="${exec_dir/#\~/%h}"
case ":$(unit_value "$service" environment.PATH):" in *":$exec_dir:"*) ;; *) fail "the service $service's PATH lacks the directory of its exec_start, $exec_dir" ;; esac
[ -n "$(unit_value "$service" environment.KUBECONFIG)" ] || fail "the service $service sets no KUBECONFIG, so a run at boot cannot reach the cluster"
[ -n "$(unit_value "$service" working_directory)" ] || fail "the service $service sets no working_directory"
grep -q "$timer" docs/operations.md || fail "docs/operations.md does not name the timer"
grep -q "for timer in .*\b$timer\b" .github/workflows/fresh-machine.yml || fail "fresh-machine.yml's guard does not read the timer $timer"
echo "the timer $timer starts $service at '$calendar', persistent, and a failed run is a failed unit"
