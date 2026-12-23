#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=../litellm/desktop_stand_ins.sh
source "$(dirname "${BASH_SOURCE[0]}")/../litellm/desktop_stand_ins.sh"
# A key file under the runner's temp directory, so no real key and no home directory is touched.
proof_dir="$RUNNER_TEMP/new-key"
key_dir="$proof_dir/age"
mkdir -p "$key_dir" "$proof_dir/bin"
# A refusal comes before the clipboard: the stand-in records any use of it.
write_desktop_stand_ins "$proof_dir/bin"
export STAND_INS="$proof_dir" PATH="$proof_dir/bin:$PATH" SOPS_AGE_KEY_FILE="$key_dir/keys.txt"
# snapshot: what lies at the key file's path, with its mode and content.
snapshot() {
  stat --format='%F %a %Y' "$SOPS_AGE_KEY_FILE" 2>/dev/null || echo none
  sha256sum "$SOPS_AGE_KEY_FILE" 2>/dev/null || true
}
check_refuses() {
  local status=0 before
  before="$(snapshot)"
  mise run secrets:new-key </dev/null 2>"$proof_dir/stderr" || status=$?
  cat "$proof_dir/stderr"
  [ "$status" != 0 ] || fail "secrets:new-key succeeded with $1"
  grep --quiet --fixed-strings -- "$2" "$proof_dir/stderr" || fail "secrets:new-key did not name $2 with $1"
  [ "$(snapshot)" = "$before" ] || fail "secrets:new-key changed what lies at $SOPS_AGE_KEY_FILE with $1"
  [ ! -e "$STAND_INS/wl-copy-arguments" ] || fail "secrets:new-key used the clipboard with $1"
  echo "refused, naming $2, and changed nothing: $1"
}
chmod 755 "$key_dir"
check_refuses "the key directory at mode 755" "mode 755"
chmod 700 "$key_dir"
touch "$SOPS_AGE_KEY_FILE.drill"
check_refuses "a drill file beside the key file" "$SOPS_AGE_KEY_FILE.drill"
rm "$SOPS_AGE_KEY_FILE.drill"
touch "$proof_dir/blocker"
SOPS_AGE_KEY_FILE="$proof_dir/blocker/age/keys.txt" \
  check_refuses "a regular file where the key directory would be" "secrets:new-key: $proof_dir/blocker is no directory"
age-keygen -o "$proof_dir/elsewhere" 2>/dev/null
chmod 600 "$proof_dir/elsewhere"
ln -s "$proof_dir/elsewhere" "$SOPS_AGE_KEY_FILE"
check_refuses "a link where the key file would be" "$SOPS_AGE_KEY_FILE is a link"
rm "$SOPS_AGE_KEY_FILE"
ln -s "$proof_dir/nothing" "$SOPS_AGE_KEY_FILE"
check_refuses "a link to nothing where the key file would be" "$SOPS_AGE_KEY_FILE is a link"
rm "$SOPS_AGE_KEY_FILE"
cp "$proof_dir/elsewhere" "$SOPS_AGE_KEY_FILE"
chmod 640 "$SOPS_AGE_KEY_FILE"
check_refuses "a key file at mode 640" "mode 640"
: >"$SOPS_AGE_KEY_FILE"
chmod 600 "$SOPS_AGE_KEY_FILE"
check_refuses "a key file without a key" "holds no age key"
