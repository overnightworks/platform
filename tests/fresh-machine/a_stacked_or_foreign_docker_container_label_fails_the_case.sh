#!/usr/bin/env bash
# The label judgement of the fresh-machine driver, run on its own: it accepts the unstacked docker-default label and
# fails on a stacked one, on another profile's and on none.
# Usage: mise exec -- tests/fresh-machine/a_stacked_or_foreign_docker_container_label_fails_the_case.sh
set -euo pipefail

# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=docker_default_label.sh
source "$(dirname "${BASH_SOURCE[0]}")/docker_default_label.sh"

(require_unstacked_docker_default "a process" "docker-default (enforce)") ||
  fail "the unstacked docker-default label was refused"
echo "ok: docker-default (enforce) is accepted"

expect_breach "stacked" "carries the AppArmor label 'docker-default//&unconfined (enforce)'" \
  require_unstacked_docker_default "a process" "docker-default//&unconfined (enforce)"
expect_breach "stacked peer" "carries the AppArmor label 'docker-default (enforce)//&unconfined'" \
  require_unstacked_docker_default "a process" "docker-default (enforce)//&unconfined"
expect_breach "another profile" "carries the AppArmor label 'cri-containerd.apparmor.d (enforce)'" \
  require_unstacked_docker_default "a process" "cri-containerd.apparmor.d (enforce)"
expect_breach "unconfined" "carries the AppArmor label 'unconfined'" \
  require_unstacked_docker_default "a process" "unconfined"
