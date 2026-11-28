# Runbook: change AI keys and budgets

Symptom: an app's budget or parallel limit, the person budget or the agents' budget changes, an app gets a new key or a
new key value, an admin needs the unlimited AI budget, or an agent stops with "budget spent".
Impact: what the apps and the people may spend through LiteLLM.

## Check

1. An agent: `mise run litellm:keys --plan`. Exit 0: LiteLLM equals `infrastructure/litellm/keys.yaml`; 2: it lists
   each field with old and new; 1: a failure or a row without a key.
2. An agent: `mise exec -- tests/litellm/key_list_count_equals_key_table_rows.sh litellm`. It ends `equal`.

## Fix

1. Budgets and limits, a pull request: `infrastructure/litellm/keys.yaml` changes, lands and Flux applies it.
2. An agent: `mise run litellm:keys`. Check 1 then exits 0.
3. A new key value for an app: it goes to `platform-secrets` first, in that repository; no command here.
4. An agent: `mise run litellm:key <app>`. It registers the value of the key `litellm_key` of the Secret `<app>` in
   namespace `<app>` as the row's key; a second run prints `<app> unchanged`, and another value under the alias is
   refused, changing nothing.
   A rotated value (step 3) takes the alias with `mise run litellm:key <app> --replace`: it deletes the old key and
   registers the Secret's value, then prints `<app> replaced`. The old value stops working at once and the app's spend
   of the period starts anew, since LiteLLM binds spend to the key. A failure between the delete and the registration
   names the alias as holding no key; the same command completes it.
5. An admin's unlimited budget, an agent, for a person the operator names: `mise run litellm:admin <username>`. A second run
   prints `<username> unchanged`.

6. An agent that is refused for its budget: `mise run litellm:keys --plan` first, since an agent without its own
   budget yet (a new member of `/agents`) rides the person budget and `litellm:keys` gives it its own. To let it speak
   again at once, `mise run litellm:reset-agent <agent-client-id>` (`agent-leonardo`): it prints the spend, resets the
   agent's own budget and waits up to 12 minutes for LiteLLM's reset job, then prints the spend it read; the agent may then spend its budget's amount again, and the personas key's own budget still bounds
   all its agents together. A budget's amount is raised in LiteLLM's page, which a later `litellm:keys` leaves as it is.
   A new member of `/agents` has its budget after the next `litellm:keys`.

Rollback: a pull request that reverts `keys.yaml`, then step 2; a replaced key is restored by putting the old value
back in `platform-secrets` and running step 4 with `--replace`.

## Escalate

`litellm:keys` names a row without a key: step 4 for that app. A failed write names what was made and what was not;
when its outcome is unknown, a value is refused or Check 2 prints `DIFFERS`, stop and ask the operator.
