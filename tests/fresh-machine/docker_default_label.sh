# shellcheck shell=bash
# Sourced by the fresh-machine driver and by the cell that judges it.

# require_unstacked_docker_default <description of the process> <label>: the AppArmor label read from
# /proc/<pid>/attr/current is Docker's profile alone. A stacked label (`docker-default//&unconfined`) lets docker-default
# refuse a signal between two processes of one container, since it allows signals only to `peer=docker-default`.
require_unstacked_docker_default() {
  [[ $2 == "docker-default (enforce)" ]] ||
    fail "$1 carries the AppArmor label '$2', not the unstacked 'docker-default (enforce)'"
}
