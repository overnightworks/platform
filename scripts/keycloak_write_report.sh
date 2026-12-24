# shellcheck shell=bash
# The words a task that writes through kcadm ends on when a step fails or a signal comes: that nothing changed, what was
# written or may have been, or that everything is written and read back. The task sets task_name, records each write in
# attempted before it is sent and sets all_read_back=true once every write reads back. Source it before the first write,
# as it owns the task's clean-up.
# shellcheck source=clean_up.sh
source "$(dirname "${BASH_SOURCE[0]}")/clean_up.sh"
attempted=()
all_read_back=false
failure=""
rerun_completes=true
say() { echo "$task_name: $1"; }
# A refusal before the first write ends in "nothing changed"; after one it names what was written or may have been.
report() {
  if [ "$rerun_completes" = false ]; then echo "$task_name: $1" >&2
  elif [ -z "${attempted[*]:-}" ]; then echo "$task_name: $1; nothing changed" >&2
  else
    written="$(printf '%s, ' "${attempted[@]}")"
    echo "$task_name: $1; written or possibly written: ${written%, }; run again to complete it" >&2
  fi
}
# fail only keeps the words, which clean_up prints, so a signal on the way out neither drops nor doubles them.
fail() { failure="$1"; exit 1; }
# fail_for_good <words>: fail for what reads back wrong in a way no further run mends, so the words stand alone.
fail_for_good() { rerun_completes=false failure="$1"; exit 1; }
# report_at_end <status> <signal>
report_at_end() {
  if [ -n "$failure" ]; then report "$failure"; return; fi
  [ -n "$2" ] || return 0
  # All is written and read back, so a signal leaves nothing to complete.
  if [ "$all_read_back" = true ]; then echo "$task_name: interrupted; everything is written and read back" >&2
  else report interrupted; fi
}
clean_up_at_end report_at_end
