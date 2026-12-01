#!/usr/bin/env bash
# Drive the fresh-machine driver against a fake sudo, first on PATH, whose guest lacks git: the driver stops at its first
# check, so no VM starts. On that exit it prints the guest's kernel version, its count of `converted to stacking` kernel
# lines, of those that name docker-default, and of apparmor="DENIED" lines with operation signal or ptrace for cri-containerd and for docker-default, or says
# the kernel log could not be read,
# and its own status stays the failure's.
# Usage: mise exec -- tests/fresh-machine/bootstrap_alone_prints_the_guests_apparmor_counts_on_a_failing_exit.sh
set -euo pipefail

# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
driver=tests/fresh-machine/bootstrap_alone_brings_a_fresh_vm_to_every_layer_ready.sh
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/bin"

cat >"$scratch/kernel.log" <<'LOG'
kernel: AppArmor: profile cri-containerd.apparmor.d converted to stacking
kernel: AppArmor: profile lxc-guest converted to stacking
kernel: AppArmor: profile docker-default converted to stacking
kernel: AppArmor: profile snap.lxd.daemon is not stacked, stacking stays off
kernel: audit: type=1400 apparmor="DENIED" operation="signal" profile="cri-containerd.apparmor.d" pid=1 signal=kill
kernel: audit: type=1400 apparmor="DENIED" operation="ptrace" profile="cri-containerd.apparmor.d" pid=2
kernel: audit: type=1400 apparmor="DENIED" operation="signal" profile="snap.lxd.daemon" pid=3 signal=term
kernel: audit: type=1400 apparmor="DENIED" operation="open" profile="cri-containerd.apparmor.d" pid=4
kernel: audit: type=1400 apparmor="DENIED" operation="signal" profile="docker-default//&unconfined" pid=5 signal=term
kernel: audit: type=1400 apparmor="DENIED" operation="signal" profile="docker-default" pid=6 signal=term
kernel: audit: type=1400 apparmor="DENIED" operation="signal" profile="docker-default" pid=7 signal=term
kernel: audit: type=1400 apparmor="DENIED" operation="open" profile="docker-default" pid=8
LOG
# The guest's kernel version is the fake uname's.
# The guest's arguments follow the `--` that ends lxc exec's own: its kernel log script runs against a fake journalctl
# that answers the canned log for the short kernel flag `-k` (the guest's journalctl refuses `--kernel`) or fails; any other guest command fails.
cat >"$scratch/bin/journalctl" <<'FAKE'
#!/usr/bin/env bash
[ "$*" = "-k --no-pager" ] || { echo "journalctl: unrecognized option '$1'" >&2; exit 1; }
[ -z "${FAKE_JOURNAL_FAILS-}" ] || { echo "no journal" >&2; exit 1; }
cat "$FAKE_KERNEL_LOG"
FAKE
cat >"$scratch/bin/uname" <<'FAKE'
#!/usr/bin/env bash
echo "7.0.0-43-fake"
FAKE
cat >"$scratch/bin/sudo" <<'FAKE'
#!/usr/bin/env bash
while [ "$1" != "--" ]; do shift; done
shift
case "$1 $3" in
  "sh "*journalctl*) exec sh -c "$3" ;;
esac
exit 1
FAKE
chmod +x "$scratch/bin/journalctl" "$scratch/bin/uname"
chmod +x "$scratch/bin/sudo"

# case id, FAKE_JOURNAL_FAILS, the line the driver prints
for case_row in "counts-read::apparmor evidence: guest kernel 7.0.0-43-fake; converted to stacking lines: 3, of them for docker-default: 1; DENIED signal or ptrace lines for cri-containerd: 2; for docker-default: 3" \
  "log-unreadable:1:apparmor evidence: the guest's kernel log could not be read"; do
  IFS=: read -r case_id journal_fails expected_line <<<"$case_row"
  case_dir="$scratch/$case_id"
  mkdir "$case_dir"
  status=0
  (cd "$repository_root" && PATH="$scratch/bin:$PATH" FAKE_KERNEL_LOG="$scratch/kernel.log" FAKE_JOURNAL_FAILS="$journal_fails" \
    FRESH_MACHINE_NAME=guest CANDIDATE_REVISION=abc123 AGE_KEY_FILE=/nonexistent RUNNER_TEMP="$case_dir" \
    GITHUB_REPOSITORY=owner/repository CANDIDATE_BIND_ADDRESS=127.0.0.1 "$driver") >"$case_dir/out" 2>&1 || status=$?
  [ "$status" -eq 1 ] || fail "$case_id: the driver ended with $status, not the failure's 1"
  [ "$(grep -c -x -F -- "$expected_line" "$case_dir/out")" -eq 1 ] ||
    fail "$case_id: the output does not hold exactly once: $expected_line"
done
echo "ok: the driver prints the guest's AppArmor counts or that they could not be read on a failing exit, and its status stays 1"
