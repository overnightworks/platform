# Runbook: install the PC

Symptom: the PC has no k3s, k3s was uninstalled, or `mise.toml` declares a host part the PC lacks.
Impact: the platform does not run on the PC before step 6.

## Check

1. An agent: `scripts/bootstrap_pc.sh --only tools`.
2. The operator: `scripts/bootstrap_pc.sh plan --detailed-exitcode`. It lists only the entry state's changes,
   which `/usr/local/bin/k3s` decides, and the pod-log parts and the timer until they are applied, and the user units
   `dev.mise.live-check`, `dev.mise.live-check-nightly`, `dev.mise.keys-check`, `dev.mise.keys-check-daily`,
   `dev.mise.github-check`, `dev.mise.github-check-daily` and `dev.mise.gpu-use-return-at-boot`, until step 11 applies
   them:
   - absent, no `mise:` ufw rule, no `/var/lib/mise/bootstrap/firewall.json`: a first install; the plan lists
     `/etc/rancher/k3s`, its two config files, the firewall and the rule;
   - absent, that rule and state file kept, `/etc/rancher` holding at most `node/password`: the uninstalled state;
     the plan lists only `/etc/rancher/k3s` and its two config files;
   - present, with `k3s-uninstall.sh` beside it: an existing install, which goes on at step 9.

- On a PC that runs Docker the plan lists every Docker row as unchanged: the three packages, `/etc/docker/daemon.json`
  and the `docker` service match. A fresh machine lists them, with `docker` as `unknown` until the packages part has
  installed its unit.
- On an installed PC the plan lists NVIDIA's one row, the toolkit, as unchanged. A fresh machine lists the toolkit and
  no driver, which is Ubuntu's; the apt source is written without a row of its own.
- Before steps 10 and 11, an agent: `loginctl show-user "$USER" --property=Linger`. It must print `Linger=yes`.

## Fix

3. The operator: `scripts/bootstrap_pc.sh --only packages,files,firewall,services`. A change of `/etc/docker/daemon.json`
   restarts Docker and every container in it, so it waits for his word. A full `scripts/bootstrap_pc.sh` run stops once
   after `bootstrap:docker-group` when it has just added the user to `docker`; after a new login, run it again. After
   an `--only` run, the operator runs `mise run bootstrap:docker-group` before step 4, which reads the kubeconfig
   through that group, and runs it again after a new login when it asks. Name `files` in every run of the packages
   part: only it masks `coturn.service` before its package arrives.
   k3s registers the `nvidia` runtime at its start because the packages part, which installs the toolkit, runs before
   `bootstrap:k3s`. A fresh machine without a driver gets Ubuntu's: `sudo ubuntu-drivers install` and a reboot.
   After a change of Docker's default addresses, an agent runs
   `tests/docker/a_port_without_an_address_answers_on_loopback_only.sh`, with `PROBE_IMAGE` set to `ci.yml`'s value, to
   prove that a port published without an address answers on the PC alone. A network keeps the default it was created
   with until it is created again.
4. The operator: `mise run bootstrap:k3s`.
5. An agent: `mise run bootstrap:flux`.
6. An agent: `mise run bootstrap:secrets`, once the age key file is in place. A public key it prints is the
   operator's to add once, read-only, in GitHub's web form.
7. The operator: `sudo systemctl start pod-logs-clean.service`, once, as the timer first runs at midnight.
8. The operator: `mise run check:pod-logs`. It passes.
9. A new pod-log part, inotify limit or journal retention, the operator: `scripts/bootstrap_pc.sh --only files,services`. For the pod-log
   parts, steps 4, 7 and 8 follow.
10. New user units that need a file of the dotfiles, such as the disk units, which run in the operator's user manager, which
    lingers; after step 1, an agent: `scripts/bootstrap_pc.sh --only dotfiles,linux-systemd-units`.
11. The user units of the live check, the key check and the GitHub settings check, two each, and the boot unit of
    `gpu:use`, which need no file; after step 1, an agent, from `~/git/platform`:
    `scripts/bootstrap_pc.sh --only linux-systemd-units`. It ends 0, and `systemctl --user list-timers
    dev.mise.live-check-nightly.timer dev.mise.keys-check-daily.timer dev.mise.github-check-daily.timer` shows the next
    elapse at 01:30 UTC, at midnight and at 03:00 UTC (the `NEXT` column), and
    `systemctl --user is-enabled dev.mise.gpu-use-return-at-boot` prints `enabled`. Reading a night: `docs/operations.md`
    OPS-24; a day's key check: OPS-64; a day's settings check: `docs/github-settings.md` GH-16.
12. The ACE-Step worker's checkpoints, on a PC that holds none, an agent, once the claim `acestep-checkpoints` of the
    namespace `songmaker` is Bound: in songmaker's checkout, `uv sync --frozen --inexact --extra acestep-worker`, then
    `scripts/download_models.sh /opt/local-path-provisioner/songmaker/acestep-checkpoints`. It fetches public
    repositories at the commits it pins and exits non-zero when the Hub does not confirm a file; run again, it completes
    an interrupted download.

Rollback: [remove a host part](remove-a-host-part.md), or [uninstall k3s](uninstall-k3s.md).

## Escalate

Any other entry state, `/etc/rancher/k3s` without `/usr/local/bin/k3s` included, or a plan that lists more: stop and
ask the operator. A `Linger=no` answer too: without lingering, Docuum, the clean timers and the live check's timer stop when he logs out. A
missing age key file comes back only from his password manager: put back the key whose recipient platform-secrets'
`.sops.yaml` names.

## Ruled

This section holds ruled sentences.

- The age key file sops reads: The PC's keys live in that file, and each age key has one copy in the operator's password
  manager. A second, hybrid key exists for the time of the move to it, and the old one is kept to open the history.
- `mise run bootstrap:k3s` installs k3s at `K3S_VERSION` on the PC from k3s's `install.sh` at that tag, only after its
  pinned sha256 matched, with k3s's own containerd and no `kubectl`, `crictl` or `ctr` link.
- `mise run bootstrap:secrets`: It then requests a reconcile of the source `platform-secrets`, and only when that is
  not Ready within a minute prints the public key to add once, read-only, in GitHub's web form, requesting a
  reconcile every 30 seconds for up to 15 minutes; then it waits for the Kustomization.
- The inotify limits: It needs sudo, so it is the operator's.
