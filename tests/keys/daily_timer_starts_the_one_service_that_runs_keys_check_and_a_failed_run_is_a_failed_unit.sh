#!/usr/bin/env bash
# Spec: OPS-64, OPS-65: the unit that runs `mise run keys:check` and the timer that starts it, judged by
# tests/daily_unit.sh; its kubeconfig lets a run at boot read the cluster.
# Usage: tests/keys/daily_timer_starts_the_one_service_that_runs_keys_check_and_a_failed_run_is_a_failed_unit.sh
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=../daily_unit.sh
source "$(dirname "${BASH_SOURCE[0]}")/../daily_unit.sh"

expect_daily_unit keys:check docs/operations.md
[ -n "$(unit_value "$service" environment.KUBECONFIG)" ] || fail "the service $service sets no KUBECONFIG, so a run at boot cannot reach the cluster"
