#!/usr/bin/env bash
# The one owner of where k3s copies the kubelet file that host/k3s/config.yaml names with `config=`: k3s overwrites this
# file at each start and keeps it after the line goes. bootstrap:k3s deletes it and tests/k3s reads it, so both ask here.
# stdout: the absolute path, nothing else; an unreadable config exits non-zero with the reason on stderr.
# Usage: scripts/k3s_kubelet_drop_in.sh
set -euo pipefail

data_dir="$("$(dirname "${BASH_SOURCE[0]}")/k3s_data_dir.sh")"
printf '%s\n' "$data_dir/agent/etc/kubelet.conf.d/10-cli-config.conf"
