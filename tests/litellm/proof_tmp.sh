#!/usr/bin/env bash
# Temporary: the mechanism made certain, then the cell 30 times in a row.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
# shellcheck source=own_session.sh
source tests/litellm/own_session.sh
project="$(mktemp -d)"
export MISE_TRUSTED_CONFIG_PATHS="$project" OWNER="$PWD/scripts/clean_up.sh"
printf '[tasks.line]\nquiet = true\nrun = "exec ./task.sh"\n\n[tasks.body]\nquiet = true\nrun = """\n#!/usr/bin/env bash\nsource ./task.sh\n"""\n' >"$project/mise.toml"
cat >"$project/task.sh" <<'TASK'
#!/usr/bin/env bash
set -euo pipefail
source "$OWNER"
clean_up() { echo "told $1 ${2:-none}" >>"$RUN/steps"; }
clean_up_at_end clean_up
exec 3<"$RUN/gate"
call() { echo ready >"$RUN/ready"; head -n 1 <&3; }
# The substitution's processes ignore INT, so they outlive both INTs and hold the pipe.
reply="$(trap '' INT; call)"
TASK
chmod +x "$project/task.sh"
# The substitution's INT is ignored; the task's own is trapped and blocked while it reads.
for task in body line; do
  declare -A counts=()
  for _ in 1 2 3 4 5; do
    RUN="$(mktemp -d)"
    mkfifo "$RUN/gate"
    exec {gate}<>"$RUN/gate"
    (cd "$project" && RUN="$RUN" exec "${in_own_session[@]}" mise run "$task") >/dev/null 2>&1 &
    run_pid=$!
    wait_for_file "$RUN/ready" "$run_pid"
    kill -INT -- "-$run_pid"
    sleep 0.2
    kill -INT -- "-$run_pid"
    sleep 2
    held="$(cat "$RUN/steps" 2>/dev/null || true)"
    echo go >&"$gate"
    wait_for_session "$run_pid"
    wait "$run_pid" || true
    outcome="while the substitution still runs: '${held:-no clean-up yet}'; at the end: '$(cat "$RUN/steps")'"
    counts["$outcome"]=$((${counts["$outcome"]-0} + 1))
    exec {gate}>&-
  done
  for outcome in "${!counts[@]}"; do echo "$task: ${counts[$outcome]} x $outcome"; done
  unset counts
done
for run in $(seq 30); do
  tests/litellm/every_end_runs_the_clean_up_once.sh >/tmp/cell.log 2>&1 || { cat /tmp/cell.log; echo "cell run $run of 30 failed"; exit 1; }
  echo "cell run $run of 30 passed"
done
