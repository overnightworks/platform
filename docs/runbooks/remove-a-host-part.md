# Runbook: remove a host part

Symptom: the kubelet's crash-loop cap, the pod-log parts, the inotify limits, the journal's retention, the disk units,
Board's messenger or the copy of containerd's AppArmor profile leave the PC.
Impact: without the cap a crashing container's restarts grow to 300 s apart, so an app that exited while Keycloak was
down stays down for minutes after it answers. Without the pod-log parts nothing deletes pod logs after the 30 days
the apps' privacy texts promise.
Deleted logs stay deleted. Without the copy, a k3s whose containerd lacks the stacked-peer rules on a kernel from 7.0.0-41
leaves every Postgres unable to signal its own processes; the copy leaves only once the exit check names it.

## Check

1. The operator: `scripts/bootstrap_pc.sh plan --detailed-exitcode`. Before each apply it lists only the change
   of the step's pull request.

## Fix

Every pull request step is an agent's. It lands before the next step, and the next step runs from a checkout at
the landed main.

The pod-log parts:

1. An agent, pull request: `pod-logs-clean.timer` gets `state = "stopped"` and `enabled = false`.
2. The operator: `scripts/bootstrap_pc.sh --only services`. systemd disables the timer while its file exists.
3. An agent, pull request: the timer's entry goes, which a plan reports unknown once its file is gone; the four
   files get `state = "absent"`; `host/k3s/config.yaml` drops its `container-log-max-files` line.
4. The operator: `scripts/bootstrap_pc.sh --only files`.
5. The operator: `mise run bootstrap:k3s`.

The inotify limits:

6. An agent, pull request: `/etc/sysctl.d/90-inotify.conf` gets `state = "absent"`.
7. The operator: `scripts/bootstrap_pc.sh --only files,services`. The kernel keeps the raised values until the next
   reboot.

The journal's retention:

8. An agent, pull request: `/etc/systemd/journald.conf.d/90-retention.conf` gets `state = "absent"`.
9. The operator: `scripts/bootstrap_pc.sh --only files,services`. The plan lists the restart of `systemd-journald`
   through the file's `notify`; the journal returns to its defaults. Deleted lines stay deleted.

The disk units:

10. An agent, pull request: every disk unit, the Trash's included, gets `state = "absent"`.
11. An agent: `scripts/bootstrap_pc.sh --only dotfiles,linux-systemd-units`. `~/.config/user-tmpfiles.d/disk.conf`,
   the uv unit's drop-in under `~/.config/systemd/user` and `~/.local/share/docuum/state.yml` stay, inert without the units.

The copy of containerd's AppArmor profile, once `tests/apparmor/containerd_template_lacks_the_stacked_peer_rules_while_the_copy_is_declared.sh`
is red, which happens in the pull request that moves `K3S_VERSION` to a k3s whose containerd holds the two rules:

12. An agent, pull request: `K3S_VERSION` and `K3S_INSTALLER_SHA256` move to that k3s, and `/etc/apparmor.d/cri-containerd.apparmor.d`
    gets `state = "absent"`.
13. The operator: `mise run bootstrap:k3s`, so that k3s runs the fixed containerd before the copy goes. A containerd
    without the rules on a kernel from 7.0.0-41 loads its own unfixed profile once none is loaded.
14. The operator: `scripts/bootstrap_pc.sh --only files,services`. The file goes; its profile stays loaded until the
    next reboot, since a reload never unloads a profile whose file is gone.
15. The operator: reboot the PC. containerd then loads its own profile, and every Postgres is Ready under it.
16. An agent, pull request: the file's entry, the service `apparmor`'s entry, `host/apparmor`, `tests/apparmor`, their two
    steps in `ci.yml` and their two globs in `tests/flux/parts.yaml` go.

The crash-loop cap, whose quick change is the same two operator steps after a pull request that sets
`maxContainerRestartPeriod` to `300s`, k3s's default, and removes the cell with its entry in `tests/flux/parts.yaml`,
since the cell fails loud for a cap that no restart tells from the default:

17. An agent, pull request: `/etc/rancher/k3s/kubelet.yaml` gets `state = "absent"`; `host/k3s/config.yaml` drops its
    `config=` line; `bootstrap:k3s` drops the file from its list; the cell
    `tests/k3s/a_crash_looping_container_restarts_within_the_kubelet_cap.sh` and its entry in `tests/flux/parts.yaml` go
    with the file's mount and the `K3S_KUBELET_SOURCE` env in `ci.yml` and the drop-in assertion in
    `tests/k3s/k3s_runs_with_the_host_config.sh`.
18. The operator: `scripts/bootstrap_pc.sh --only files`.
19. The operator: `mise run bootstrap:k3s`. It restarts k3s, also after a restart for another reason, and deletes k3s's
    copy of the file first, since k3s keeps the copy and its cap otherwise; running pods stay.

Board's messenger (`systemctl --user stop dev.mise.board-messenger` stops its copying of the operator's open cards to
Board at once, until the next boot or apply of the units part):

20. An agent, pull request: the unit `board-messenger` gets `state = "absent"`, since deleting its entry leaves it
    installed and starting at boot; the task `bootstrap:messenger`, its entry in `[tasks.bootstrap]`, its two cells in
    `tests/bootstrap` with their support file and their steps in `ci.yml` go.
21. An agent: `scripts/bootstrap_pc.sh --only linux-systemd-units`, then deletes `~/.local/share/platform/board`. The
    cards already copied stay at Board; no shipped command deletes them, and deleting them is a write to Board's live
    database, after a backup and with the operator's yes. The seat stands until the operator sends Babbage away.

Rollback: [install the PC](install-the-pc.md), steps 9, 10 and 12.

## Escalate

A plan that lists more than the step's change, or `bootstrap:k3s` stopping: stop and ask the operator.
