#!/usr/bin/env bash
# The one owner of where k3s keeps its data: the data-dir that host/k3s/config.yaml sets, plain, quoted or with a
# comment, else k3s's default. host:paths lists it and scripts/k3s_kubelet_drop_in.sh builds a path under it, so both
# read it here.
# stdout: the absolute directory, nothing else; an unreadable config exits non-zero with the reason on stderr.
# Usage: scripts/k3s_data_dir.sh
set -euo pipefail

k3s_config="$(dirname "${BASH_SOURCE[0]}")/../host/k3s/config.yaml"
readonly k3s_config
readonly k3s_default_data_dir=/var/lib/rancher/k3s

[ -r "$k3s_config" ] || { echo "k3s:data-dir: $k3s_config is unreadable" >&2; exit 1; }
data_dir="$(sed -n 's/^data-dir:[[:space:]]*"\{0,1\}\([^"#[:space:]]*\)"\{0,1\}[[:space:]]*\(#.*\)\{0,1\}$/\1/p' "$k3s_config")"
printf '%s\n' "${data_dir:-$k3s_default_data_dir}"
