#!/usr/bin/env bash
# Proves that the source mise.toml declares installs the package that holds the runtime daemon.json names, from nothing
# and again.
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
runtime="$(mise exec -- yq -p json -oy '.runtimes.nvidia.path' host/docker/daemon.json)"
[ -n "$runtime" ] && [ "$runtime" != null ] || fail "host/docker/daemon.json names no nvidia runtime path"
mapfile -t source_uris < <(mise exec -- yq -p toml -oy '.bootstrap.apt.sources[].uris' mise.toml)
[ "${#source_uris[@]}" -gt 0 ] || fail "mise.toml declares no apt source"

scripts/bootstrap_pc.sh --only packages --yes

runtime_file="$(command -v "$runtime")" || fail "$runtime is not on PATH after the packages part"
runtime_file="$(readlink -f "$runtime_file")"
package="$(dpkg -S "$runtime_file" | cut -d: -f1)"
[ -n "$package" ] || fail "no package owns $runtime_file"
"$runtime" --version

# The installed version's origin lines, as apt-cache policy prints them under its `***` line.
origins="$(apt-cache policy "$package" | awk '/^ \*\*\* /{ on = 1; next } on && /^ {8}/{ print $2; next } on{ on = 0 }')"
origin_declared=false
for uri in "${source_uris[@]}"; do
  grep -qxF "$uri" <<<"$origins" && origin_declared=true
done
"$origin_declared" || fail "$package comes from '${origins//$'\n'/ }', none of the declared sources ${source_uris[*]}"

source_files=(/etc/apt/sources.list.d/mise-*.sources)
[ -f "${source_files[0]}" ] || fail "the packages part wrote no mise-*.sources file"
before="$(sha256sum "${source_files[@]}")"
scripts/bootstrap_pc.sh --only packages --yes
mise bootstrap packages status --missing || fail "a second run left a package differing from mise.toml"
[ "$(sha256sum "${source_files[@]}")" = "$before" ] || fail "a second run rewrote a source file"
plan="$(mise bootstrap plan 2>&1 || true)"
# A plan that failed prints no package row, which would pass the check below without checking anything.
declared="$(mise exec -- yq -p toml -oy '.bootstrap.packages | keys | .[] | select(test("nvidia"))' mise.toml)"
[ -n "$declared" ] || fail "mise.toml declares no NVIDIA package"
grep -qF "package:$declared" <<<"$plan" || fail "mise bootstrap plan has no row for $declared: $plan"
# A row that changes something starts with its change; `unchanged` rows are the entries that already match.
changing_rows="$(grep -i nvidia <<<"$plan" | grep -v '^unchanged ' || true)"
[ -z "$changing_rows" ] || fail "the plan after the second run lists an NVIDIA row: $changing_rows"
echo "$runtime is $runtime_file of $package, which comes from ${origins//$'\n'/ }, and a second run changed nothing"
