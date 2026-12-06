# platform

## Commands

`mise tasks` lists every task; all need the locked tools: `scripts/bootstrap_pc.sh --only tools`.

- `quality check`: the repository's rules; needs quality at the pin in `ci.yml`, installed by `bootstrap:hook`.
- `mise run github:test` and `cloudflare:test`: check `src/opentofu`'s roots; tools only.
- `mise run legal:test`: tests `src/legal`; `legal:check <key> <dir>`: checks an app's legal files; needs its checkout.
- `mise run keys:check`: keys ending within 30 days or refused; the PC.
- The operator's: `secrets:new-key` (the age key; one copy, in his password manager), `check:pod-logs`
  (sudo), `keycloak:admin` (his console sign-in) and `litellm:ui` (the page password to his clipboard).
- An agent runs `bootstrap:secrets` once the age key file is in place, `litellm:admin <username>` only for a person he
  names, `gpu:use <songs|speech>` only inside a window he named and `gpu:use free` for a prepared measurement at most
  once per day, 60 minutes, with the 1-minute load below 6 and no `speak.ended` or `hearing.measured` in the 15 minutes
  before, at any hour; its only live reads: `db:read <namespace>` (Postgres, SQL on stdin), `logs:count` (log events,
  counts only).
- `offline`/`online` take the public names off and back: `docs/runbooks/take-the-platform-offline.md`.
- `admission:pause` and `admission:resume` are the head's: suspend and restore the attestation check.

## Rules

- Never edit a generated file: after `mise.toml` run `mise lock`; regenerate with `flux:export`,
  `charts:render` or `legal:build`; `.terraform.lock.hcl` comes from `tofu providers lock -platform=linux_amd64`.
- helm runs only in `charts:render`, never on the PC.
- On the PC run only the bootstrap parts and sub-tasks a slice names, never `mise bootstrap` or
  `scripts/bootstrap_pc.sh` without `--only` (`plan --detailed-exitcode` aside), as others share the PC.
- On the PC `secrets:age-secret` runs only through `bootstrap:secrets`, since a bare run reads `~/.kube/config`.
- A cell is a script under `tests/<area>/` named for what it proves, run by `ci.yml` or `fresh-machine.yml`;
  it joins the part of `tests/flux/parts.yaml` declaring its layers.
- A bump comes from Renovate's Dependency Dashboard, a release at least 7 days old unless it fixes a vulnerability.
  A Keycloak or LiteLLM bump proves itself on a restored copy; a Keycloak bump compares `realm.yaml`'s `profile` and
  `email` scopes and `default-user-profile.json` with its own; read the hooks of a chart rendered with `--no-hooks`.
- A new PC-only source joins `PC_ONLY_SOURCE` in `scripts/verify_image_release.sh`.

## Owners

- A GitHub setting `src/opentofu/github` holds changes only through that root and `scripts/apply_opentofu.sh github`.
- `infrastructure/admission/image-vendors.yaml` is the one vendor list, which `images` and the admission layer read;
  platform's head owns it. An entry changes only when a vendor is added or removed, with its first or last ref, in a
  pull request; its review checks the vendor's page and that the repository is no app of ours.
- The tunnel's lines, the ConfigMap in `infrastructure/cloudflared/config.yaml`, change only in a pull request.
- The sections under `infrastructure/legal/sections/` stand word for word: a changed sentence is the operator's.
- quality owns the gate, its workflows and its docs; the jobs and pins here follow its README and `docs/`.

## Documents

- `docs/ARCHITECTURE.md`: read before changing a layer, a boundary or who reaches what.
- `docs/app.md`: read when an app moves onto the platform or changes how it runs.
- `docs/people.md`: read when an app answers the people routes.
- `docs/personal-data.md`: read when a change touches a log, a store, a backup or what LiteLLM or speech admits.
- `docs/operations.md`: read when a change touches an alert, a check, a page's reach, the PC's disk or the AI budgets.
- `docs/github-settings.md`: read before changing `src/opentofu/github`.
- `docs/cloudflare-zone.md`: read before changing `src/opentofu/cloudflare`.
- `docs/legal-sections.md`: read when an app's legal files or `legal:check` change.
- `docs/runbooks/`: read before a step on the PC, a host check, a restore or a change of AI keys, budgets or group.
