# platform

## Commands

`mise tasks` lists every task; all need locked tools: `scripts/bootstrap_pc.sh --only tools`.

- `quality check`: the repository's rules; needs `ci.yml`'s quality pin (`bootstrap:hook`).
- `github:test`/`cloudflare:test`: check `src/opentofu`'s roots; tools only.
- `legal:test`: `src/legal`; `legal:check <key> <dir>`: an app's legal files; needs its checkout.
- `keys:check`: keys ending within 30 days or refused, and writes his key page (`keys:page-file`); the PC.
- The operator's: `secrets:new-key` (age keys; one copy each, in his password manager), `check:pod-logs`
  (sudo), `keycloak:admin` (his console sign-in) and `litellm:ui` (page password to his clipboard).
- After each Board release an agent runs `bootstrap:messenger`, then the units part (`scripts/bootstrap_pc.sh --only
  linux-systemd-units`), and records it in Board's release item (`docs/operations.md`, Board's messenger).
- An agent runs `bootstrap:secrets` once the age key file exists, `litellm:admin <username>` only for a person he
  names, `gpu:use <songs|speech>` only in a window he named and `gpu:use free` for a prepared measurement at most
  daily, 60 minutes, any hour, 1-minute load below 6, no `speak.ended` or `hearing.measured` 15 minutes before,
  `gpu:use return` only to end its own `free`; only live reads: `db:read <namespace>` (Postgres, SQL on stdin),
  `logs:count` (event counts only).
- `offline`/`online` take the public names off and back: `docs/runbooks/take-the-platform-offline.md`.
- `admission:pause`/`admission:resume` are the head's: suspend and restore the attestation check.

## Rules

- Never edit a generated file: after `mise.toml` run `mise lock`; regenerate with `flux:export`,
  `charts:render` or `legal:build`; `.terraform.lock.hcl` is from `tofu providers lock -platform=linux_amd64`.
- helm runs only in `charts:render`, never on the PC.
- On the PC run only the bootstrap parts and sub-tasks a slice names, never `mise bootstrap` or
  `scripts/bootstrap_pc.sh` without `--only` (`plan --detailed-exitcode` aside), as others share the PC.
- On the PC `secrets:age-secret` runs only through `bootstrap:secrets`, as a bare run reads `~/.kube/config`.
- A cell is a script under `tests/<area>/` named for what it proves, run by `ci.yml` or `fresh-machine.yml`; a
  cluster cell is an entry in `cells:` of its part in `tests/flux/parts.yaml`.
- A bump comes from Renovate's Dependency Dashboard, a release at least 7 days old unless it fixes a vulnerability.
  A Keycloak or LiteLLM bump proves itself on a restored copy; a Keycloak bump compares `realm.yaml`'s `profile` and
  `email` scopes and `default-user-profile.json` with its own; read the hooks of a chart rendered with `--no-hooks`.

## Owners

- A GitHub setting `src/opentofu/github` holds changes only through that root and `scripts/apply_opentofu.sh github`.
- `infrastructure/admission/image-vendors.yaml` is the one vendor list, read by admission and the cluster job's release checks;
  platform's head owns it. An entry changes only when a vendor is added or removed, with its first or last ref, in a
  pull request; its review checks the vendor's page and that the repository is no app of ours.
- The tunnel's lines in `infrastructure/cloudflared/config.yaml` change only in a pull request.
- Sections under `infrastructure/legal/sections/` stand word for word: a changed sentence is the operator's.
- quality owns the gate, its workflows and docs; jobs and pins here follow its README and `docs/`.

## Documents

- `docs/ARCHITECTURE.md`: read before changing a layer, a boundary or who reaches what.
- `docs/app.md`: read for an app's move onto the platform or how it runs.
- `docs/people.md`: read for an app's people routes.
- `docs/people-sharing.md`: read for the yes to agents.
- `docs/personal-data.md`: read for a log, a store, a backup or what LiteLLM or speech admits.
- `docs/operations.md`: read for an alert, a check, a page's reach, the PC's disk or AI budgets.
- `docs/github-settings.md`: read before changing `src/opentofu/github`.
- `docs/cloudflare-zone.md`: read before changing `src/opentofu/cloudflare`.
- `docs/legal-sections.md`: read for an app's legal files or `legal:check`.
- `docs/runbooks/`: read before a PC step, a host check, a restore or changing AI keys, budgets or group.
