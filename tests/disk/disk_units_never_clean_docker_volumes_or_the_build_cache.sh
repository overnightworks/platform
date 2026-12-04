#!/usr/bin/env bash
# Spec: OPS-12. A cluster-free cell: no systemd unit the bootstrap installs runs a Docker command, so Docker's volumes
# and its build cache are never cleaned, except Docuum, which deletes images and names no volume or cache; and the
# disk's tmpfiles line names no path of Docker's data.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
docker_commands="$(mise exec -- yq -p toml -oy '.bootstrap.linux.systemd.units | to_entries | .[] | select(.key != "docuum") | select(.value.exec_start // "" | test("docker|buildx|buildkit")) | .key' mise.toml)"
[ -z "$docker_commands" ] || fail "the units '$docker_commands' run a Docker command"
docuum_start="$(mise exec -- yq -p toml -oy '.bootstrap.linux.systemd.units.docuum.exec_start' mise.toml)"
! grep -qiE 'volume|builder|buildx|buildkit|prune|system' <<<"$docuum_start" ||
  fail "Docuum's ExecStart names a volume, the build cache or a prune: $docuum_start"
! grep -qiE 'docker|containerd|buildkit' host/disk/user-tmpfiles.conf ||
  fail "the disk's tmpfiles line names a path of Docker's data"
echo "no unit runs a Docker command but Docuum, Docuum names no volume or build cache, and the tmpfiles line names no Docker path"
