#!/usr/bin/env bash
# Spec: OPS-113. A cluster-free cell: the uv clean's service keys of mise.toml and the start limit of its drop-in, read
# from their owners, so no value chosen there is restated here: systemd reads them, a failed run is tried again within
# the day, the limit is reached before its own window ends, and the window is over before the timer's next run.
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
command -v systemd-analyze >/dev/null || apt-get install --yes --no-install-recommends systemd >/dev/null
# The seconds uv waits for its cache's lock before it gives up, its default UV_LOCK_TIMEOUT: the longest a run that
# meets a held lock lasts.
lock_wait_seconds=300
units=.bootstrap.linux.systemd.units
toml_value() { mise exec -- yq -p toml -oy "$1 // \"\"" mise.toml; }
service_value() { toml_value "${units}[\"uv-cache-clean\"].$1"; }

[ "$(service_value restart)" = on-failure ] || fail "a failed uv clean is not tried again: restart is '$(service_value restart)'"
dropin="$(toml_value '.dotfiles | to_entries | .[] | select(.key | test("/systemd/user/dev\.mise\.uv-cache-clean\.service\.d/[^/]+\.conf$")) | .value.source')"
[ -f "$dropin" ] || fail "mise.toml writes no drop-in of the uv clean's service: '$dropin'"

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/uv-cache-clean.service.d"
cp "$dropin" "$scratch/uv-cache-clean.service.d/"
cat >"$scratch/uv-cache-clean.service" <<UNIT
[Service]
Type=$(service_value type)
ExecStart=/bin/true
Restart=$(service_value restart)
RestartSec=$(service_value restart_sec)
UNIT
verified="$(systemd-analyze verify --man=no --recursive-errors=no "$scratch/uv-cache-clean.service" 2>&1)" ||
  fail "systemd does not accept the service: $verified"
! grep -qF "$scratch" <<<"$verified" || fail "systemd complains about the service: $verified"

dropin_value() { sed -n "s/^$1=//p" "$dropin"; }
burst="$(dropin_value StartLimitBurst)"
window="$(dropin_value StartLimitIntervalSec)"
[ -n "$burst" ] && [ -n "$window" ] || fail "the drop-in $dropin sets no start limit"
window_seconds="$(seconds_of_timespan "$window")"
pause_seconds="$(seconds_of_timespan "$(service_value restart_sec)")"
[ "$burst" -ge 2 ] || fail "a start limit of $burst allows no retry"
[ "$pause_seconds" -lt 86400 ] || fail "the retry waits $pause_seconds seconds, a day or more"
[ $((burst * (pause_seconds + lock_wait_seconds))) -lt "$window_seconds" ] ||
  fail "$burst runs that each wait $pause_seconds seconds do not fit in the limit's window of $window_seconds, so it never stops them"

timer="$(toml_value "$units | to_entries | .[] | select(.value.unit == \"uv-cache-clean\") | .value.on_calendar")"
elapses="$(systemd-analyze calendar --iterations=2 "$timer")" || fail "systemd-analyze does not parse the calendar '$timer'"
mapfile -t elapse_times < <(sed -n 's/^ *Next elapse: //p; s/^ *Iteration #[0-9]*: //p' <<<"$elapses" | while read -r line; do date -d "$line" +%s; done)
[ "${#elapse_times[@]}" = 2 ] || fail "the calendar '$timer' yields ${#elapse_times[@]} elapses, not 2"
[ "$window_seconds" -lt $((elapse_times[1] - elapse_times[0])) ] ||
  fail "the limit's window of $window_seconds seconds reaches into the timer's next run, which it could refuse"
echo "a failed uv clean is tried again after $pause_seconds seconds, $burst starts at most in $window_seconds seconds, over before the next run of '$timer'"
