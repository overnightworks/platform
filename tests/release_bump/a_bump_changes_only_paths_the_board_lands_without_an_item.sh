#!/usr/bin/env bash
# Prove that a bump pull request may land without a work item: every path a computed bump with changed legal copies
# changes in the fixture world, and every release Component the tree holds, is named by dependency_paths of
# .aco/board.toml, read by aco's rule: an entry ending in / names every path below it, any other exactly one path.
# Usage: mise exec -- tests/release_bump/a_bump_changes_only_paths_the_board_lands_without_an_item.sh
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"

app_release 2026.11.24.1 text
registry_add ghcr.io/overnightworks/hopin 2026.11.24.1
(cd "${checkout}" && "${repository_root}/scripts/release_bump_compute.sh" hopin "${work}/output") >"${work}/compute.log" 2>&1 ||
  fail "the compute step failed: $(cat "${work}/compute.log")"
clone_main "${work}/applied"
git -C "${work}/applied" apply --index "${work}/output/patch"
mapfile -t changed < <(git -C "${work}/applied" diff --cached --name-only)
for copied in '^infrastructure/legal/app-texts/' '^infrastructure/legal/app-texts\.toml$' '^infrastructure/legal/built/'; do
  printf '%s\n' "${changed[@]}" | grep -q "${copied}" || fail "the computed bump changes no path like ${copied}, so it proves less than it says"
done
mapfile -t components < <(git -C "${repository_root}" ls-files 'apps/*/release/kustomization.yaml')
[ "${#components[@]}" -gt 0 ] || fail "the tree holds no release Component"

mapfile -t entries < <(yq -p toml -o yaml '.dependency_paths[]' "${repository_root}/.aco/board.toml")
named() {
  local entry
  for entry in "${entries[@]}"; do
    case "${entry}" in
      */) [[ $1 != "${entry}"* ]] || return 0 ;;
      *) [ "$1" != "${entry}" ] || return 0 ;;
    esac
  done
  return 1
}
outside=()
for path in "${changed[@]}" "${components[@]}"; do
  named "${path}" || outside+=("${path}")
done
[ "${#outside[@]}" -eq 0 ] || fail "dependency_paths does not name: ${outside[*]}"
echo "every path of a bump with legal copies and every release Component is named by dependency_paths"
