# GitHub settings

Reader: whoever changes `src/opentofu/github`, and the fleet's heads and quality, whose gate its rulesets require.

## What `src/opentofu/github` declares

Ruled by the operator: GH-1 and GH-2; decided by the head: GH-7 and GH-8.

- GH-1: `src/opentofu/github/`: the security and merge settings of the managed fleet repositories and, in the child module
  `organization/`, the organisation's five rulesets (`main: PR only`, `quality / verdict required`, `release tags are
  immutable`, `code scanning: high or higher blocks the merge` and `main: only the organisation admin updates platform`,
  each with `prevent_destroy` and enforcement `active`), the schemas of the properties `quality_gate` and
  `code_scanning_exempt` and platform-secrets' one value of the latter, every resource also `destroy = false`;
  `organization.tf` holds the module call and the `import` blocks by id. Only the fifth ruleset has a bypass actor: it
  applies the `update` rule to platform's default branch, and the organisation admin is exempt from it, so the admin alone
  updates platform's main, through a pull request that `main: PR only` still demands; an integration and any other actor
  are refused.

- GH-2: The ruleset `quality / verdict required` reaches a repository only through `quality_gate=true`, requires the check
  `quality / verdict` pinned to GitHub Actions (`integration_id` 15368) and is quality's contract; the property's values
  are quality's merge command's and never declared, and the schema's `role` stays as set on GitHub.

- GH-7: The ruleset `code scanning: high or higher blocks the merge` requires CodeQL at `high_or_higher` with `alerts_threshold`
  `none` on the default branch of every `quality_gate=true` repository except one whose `code_scanning_exempt` is `true`,
  which only platform-secrets carries and only organisation actors set.

- GH-8: The environment `release-bump` on platform, in `release_bump.tf`, admits branches by custom policies, never "protected
  branches only", with one policy for the branch `main`, so only a run on main reads it. It holds only the release App's
  key, which `mise run release:create-app` stores and no declaration names. Both objects are also `prevent_destroy` and
  `destroy = false`. ([the runbook](runbooks/create-or-replace-the-release-app.md))

## How a change reaches GitHub (`scripts/apply_opentofu.sh github`)

Ruled by the operator.

- GH-3: `scripts/apply_opentofu.sh github` plans the GitHub settings `src/opentofu/github` declares, with the operator's own gh
  login, on any commit and without writing state (exit 0 no change, 2 changes, 1 failure).

- GH-4: `--apply` applies that run's own plan, only from a clean `origin/main`.

- GH-5: A plan with a `delete` action, a replacement included, fails with exit 1 on both runs, names each address and applies
  nothing; a deliberate removal is a `removed` block with `lifecycle { destroy = false }`, which plans a forget. A
  repository leaves `managed` and that forget is applied before the repository is archived, since GitHub refuses the
  refresh of an archived repository's objects. A `for_each` key is forgotten by the resource's own `destroy = false`
  lifecycle, because OpenTofu rejects a `removed` block for one instance.

- GH-6: An imported object's state carries no `skip_destroy` until an apply writes it, so removing a block can plan a delete;
  the command refuses any such plan, which closes it for every object of the root.

GH-3 to GH-6 hold equally for `scripts/apply_opentofu.sh cloudflare`, the same code path with its own state, cache,
lock and kept plan; [the Cloudflare zone reference](cloudflare-zone.md) names its one difference, the credential.
