#!/usr/bin/env bash
set -eo pipefail
# Usage: tests/bootstrap/hooks_path_stays_unset_when_quality_cannot_install.sh
# shellcheck source=release_support.sh
source "$(dirname "${BASH_SOURCE[0]}")/release_support.sh"

# refuses <scenario> <text of the refusal> <function that makes the world>: bootstrap:hook fails with the text, installs no
# quality and leaves core.hooksPath unset. The function runs in the new world and may set hook_environment.
refuses() {
  local scenario="$1" text="$2" make_world="$3"
  hook_environment=()
  new_world "$scenario"
  "$make_world"
  if run_hook "${hook_environment[@]}" >"$scratch/$scenario.log"; then fail "$scenario: bootstrap:hook passed: $(cat "$scratch/$scenario.log")"; fi
  grep -qF "bootstrap:hook: $text" "$scratch/$scenario.log" || fail "$scenario: the task named no '$text': $(cat "$scratch/$scenario.log")"
  [ ! -e "$world/home/.local/bin/quality" ] || fail "$scenario: quality is linked"
  if in_world git config --global --get core.hooksPath; then fail "$scenario: core.hooksPath is set"; fi
  echo "$scenario: $text"
}

released() {
  add_release v9.9.9 "${1:-9.9.9}"
  pin_gate "$release_commit"
}
# A proxy nobody listens on and no redirect to the local repository, so git cannot read the tags.
tags_unreachable() {
  released
  : >"$world/home/.gitconfig"
  hook_environment=(HTTPS_PROXY=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9)
}
pin_names_no_tag() {
  released
  pin_gate 0123456789012345678901234567890123456789
}
no_wheel_set() {
  released
  rm "$world/releases/v9.9.9/requirements.txt"
}
wheel_differs_from_its_hash() {
  released
  sed -i 's/--hash=sha256:[0-9a-f]*/--hash=sha256:0000000000000000000000000000000000000000000000000000000000000000/' \
    "$world/releases/v9.9.9/requirements.txt"
}
wheel_without_a_hash() {
  released
  sed -i 's/ --hash=.*//' "$world/releases/v9.9.9/requirements.txt"
}
# A source archive whose in-tree backend hands over the wheel, so an install that builds would succeed offline.
source_archive_instead_of_a_wheel() {
  released
  local release="$world/releases/v9.9.9" source="$world/source/overnightworks_quality-9.9.9" archive
  archive="$release/overnightworks_quality-9.9.9.tar.gz"
  mkdir -p "$source"
  cp "$release"/*.whl "$source/prebuilt.whl"
  printf '[build-system]\nrequires = []\nbuild-backend = "backend"\nbackend-path = ["."]\n\n[project]\nname = "overnightworks-quality"\nversion = "9.9.9"\n' \
    >"$source/pyproject.toml"
  cat >"$source/backend.py" <<'BACKEND'
import os
import shutil


def build_wheel(wheel_directory, config_settings=None, metadata_directory=None):
    name = "overnightworks_quality-9.9.9-py3-none-any.whl"
    shutil.copy(os.path.join(os.path.dirname(__file__), "prebuilt.whl"), os.path.join(wheel_directory, name))
    return name
BACKEND
  tar --create --gzip --file "$archive" --directory "$world/source" overnightworks_quality-9.9.9
  rm "$release"/*.whl
  printf 'overnightworks-quality @ file://%s --hash=sha256:%s\n' "$archive" "$(sha256sum "$archive" | cut -d' ' -f1)" \
    >"$release/requirements.txt"
}
wheel_is_another_version() {
  released 9.9.8
}

# A uv whose `pip install` leaves a RECORD that names a bin file the environment lacks, as quality's ruff did, beside an
# earlier release that the refused install must leave in place. mise puts the uv of its tools before the world's bin, so the
# stand-in takes its place only with that tool disabled.
install_whose_record_names_a_missing_bin_file() {
  released
  mkdir -p "$world/home/.local/share/platform/quality/v9.9.8"
  local real_uv
  real_uv="$(command -v uv)"
  {
    printf '#!/usr/bin/env bash\nreal_uv=%q\n' "$real_uv"
    cat <<'UV'
"$real_uv" "$@" || exit $?
if [ "$1 $2 $3" = "--no-config pip install" ]; then
  while [ "$1" != --python ]; do shift; done
  printf '../../../bin/ruff,,\n' >>"$(dirname "$2")"/../lib/python*/site-packages/*.dist-info/RECORD
fi
UV
  } >"$world/bin/uv"
  chmod +x "$world/bin/uv"
  hook_environment=(MISE_DISABLE_TOOLS=aqua:astral-sh/uv)
}

refuses the_tags_cannot_be_read "git could not read quality's tags" tags_unreachable
refuses the_pin_names_no_tag "no single release tag of quality names the gate pin" pin_names_no_tag
refuses the_release_has_no_wheel_set "$quality_url/releases/download/v9.9.9/requirements.txt cannot be downloaded" no_wheel_set
refuses the_wheel_differs_from_its_hash "uv could not install quality v9.9.9" wheel_differs_from_its_hash
refuses the_requirement_has_no_hash "uv could not install quality v9.9.9" wheel_without_a_hash
refuses the_release_names_a_source_archive_to_build "uv could not install quality v9.9.9" source_archive_instead_of_a_wheel
refuses the_wheel_is_another_version_than_the_tag "the quality installed from $quality_url/releases/download/v9.9.9 is not version 9.9.9" wheel_is_another_version

refuses the_install_has_a_record_naming_a_bin_file_it_lacks \
  "a RECORD of quality's environment names files that are not installed: " install_whose_record_names_a_missing_bin_file
[ -d "$world/home/.local/share/platform/quality/v9.9.8" ] || fail "the refused install removed the earlier release"

# An installed quality whose RECORD names a bin file and an unmoved wheel script the environment lacks, as quality's ruff
# did: a second run at the same pin finds the receipt, installs nothing and must still refuse, with core.hooksPath unset.
scenario=the_record_names_a_bin_file_that_is_not_installed
new_world "$scenario"
released
run_hook >"$scratch/$scenario.first.log" || fail "$scenario: the first bootstrap:hook failed: $(cat "$scratch/$scenario.first.log")"
printf '../../../bin/ruff,,\nruff-0.0.0.data/scripts/ruff,,\n' >>"$world"/home/.local/share/platform/quality/v9.9.9/venv/lib/python*/site-packages/*.dist-info/RECORD
in_world git config --global --unset core.hooksPath
if run_hook >"$scratch/$scenario.log"; then fail "$scenario: bootstrap:hook passed: $(cat "$scratch/$scenario.log")"; fi
grep -qF "bootstrap:hook: a RECORD of quality's environment names files that are not installed: " "$scratch/$scenario.log" ||
  fail "$scenario: the task named no missing file: $(cat "$scratch/$scenario.log")"
for missing_path in /venv/bin/ruff /site-packages/ruff-0.0.0.data/scripts/ruff; do
  grep -qF "$missing_path" "$scratch/$scenario.log" || fail "$scenario: the task named not the missing $missing_path: $(cat "$scratch/$scenario.log")"
done
if in_world git config --global --get core.hooksPath; then fail "$scenario: core.hooksPath is set"; fi
echo "$scenario: refused"
