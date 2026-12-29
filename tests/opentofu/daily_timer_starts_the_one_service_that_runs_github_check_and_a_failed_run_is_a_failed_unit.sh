#!/usr/bin/env bash
# Spec: GH-16: the unit that runs `mise run github:check` and the timer that starts it, judged by tests/daily_unit.sh.
# Usage: tests/opentofu/daily_timer_starts_the_one_service_that_runs_github_check_and_a_failed_run_is_a_failed_unit.sh
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=../daily_unit.sh
source "$(dirname "${BASH_SOURCE[0]}")/../daily_unit.sh"

expect_daily_unit github:check docs/github-settings.md
