# Runbook: change AI keys and budgets

Symptom: an app's budget or parallel limit, the person budget or the agents' budget changes, an app gets a new key or a
new key value, an admin needs the unlimited AI budget, or an agent stops with "budget spent".
Impact: what the apps and the people may spend through LiteLLM.

## Check

1. An agent: `mise run litellm:keys --plan`. Exit 0: LiteLLM follows `infrastructure/litellm/keys.yaml`; 2: it lists
   each field with old and new; 1: a failure or a row without a key. An amount set in LiteLLM's page is listed beside
   the table's, with their count, and is no change.
2. An agent: `mise exec -- tests/litellm/key_list_count_equals_key_table_rows.sh litellm`. It ends `equal`.

## Fix

1. Limits and the starting amounts of new budgets and keys, a pull request: `infrastructure/litellm/keys.yaml` changes,
   lands and Flux applies it. An existing budget's or key's amount is not changed this way but in LiteLLM's page
   (step 7).
2. An agent: `mise run litellm:keys`. Check 1 then exits 0.
3. A new key value for an app: it goes to `platform-secrets` first, in that repository; no command here.
4. An agent: `mise run litellm:key <app>`. It registers the value of the key `litellm_key` of the Secret `<app>` in
   namespace `<app>` as the row's key; a second run prints `<app> unchanged`, and another value under the alias is
   refused, changing nothing.
   A rotated value (step 3) takes the alias with `mise run litellm:key <app> --replace`: it deletes the old key and
   registers the Secret's value with the old key's live amount, then prints `<app> replaced`. The old value stops
   working at once and the app's spend of the period starts anew, since LiteLLM binds spend to the key. A failure between the delete and the registration
   names the alias as holding no key and the old key's amount; `--replace` then refuses, having no amount to carry, and
   `mise run litellm:key <app>` makes the key with the table's starting amount, so the old amount is set again in the page.
5. An admin's unlimited budget, an agent, for a person the operator names: `mise run litellm:admin <username>`. A second run
   prints `<username> unchanged`.

6. An agent that is refused for its budget: `mise run litellm:keys --plan` first, since an agent without its own
   budget yet rides the person budget and `litellm:keys` gives it its own. To let it speak again at once,
   `mise run litellm:reset-agent <agent-client-id>` (`agent-leonardo`): it prints the spend, resets the agent's own
   budget and waits up to 4 minutes for LiteLLM's reset job, then prints the spend it read; the agent may then spend
   its budget's amount again, and the personas key's own budget still bounds all its agents together. A budget's
   amount is raised in LiteLLM's page (step 7), which a later `litellm:keys` leaves as it is. A new member of `/agents`
   has its budget after the next `litellm:keys`.
7. The operator, for an amount without a pull request or a deploy: `mise run litellm:ui` on the PC. It opens LiteLLM's
   own page on the loopback at the Service's port, prints the address and the username and puts the password on the
   clipboard (`wl-copy`); Ctrl-C or one hour ends it and clears the clipboard. It refuses a busy port, a Deployment
   `litellm` that is not Available and a `ui_username` or `ui_password` of the Secret `litellm` (which
   `platform-secrets` holds) that is
   empty or not one printable line. In the page a budget row's amount and a key's amount change; the key's form sends
   the key's metadata, models, period and parallel limit with the amount, which the k3d cell proves LiteLLM keeps,
   `enable_prompt_caching` included. The page shows spend per customer under the `fp-` fingerprint, not a name, and
   resets no customer's spend (step 6 does, for an agent). `litellm:keys` keeps an amount set here for the person budget,
   an app key or an agent's budget, and the live amounts come back with LiteLLM's database backup.

Rollback: a pull request that reverts `keys.yaml`, then step 2, restores its limits and the starting amounts of what is
made afterwards, not the live amount of a budget or key that exists: that is set again in LiteLLM's page (step 7) or
comes back with LiteLLM's database backup. A replaced key is restored by putting the old value back in
`platform-secrets` and running step 4 with `--replace`.

## Escalate

`litellm:keys` names a row without a key: step 4 for that app. A failed write names what was made and what was not;
when its outcome is unknown, a value is refused or Check 2 prints `DIFFERS`, stop and ask the operator.
