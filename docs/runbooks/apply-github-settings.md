# Runbook: apply the GitHub settings

Symptom: a change to `src/opentofu/github` landed on `main`, a fleet repository's settings drifted from it, or the daily
check opened its item.
Impact: the security and merge settings of the managed repositories and the organisation's rulesets.

## Check

1. An agent, with the operator's own gh login: `scripts/apply_opentofu.sh github`, on any commit. Exit 0: no change;
   2: the changes it lists; 1: a failure, a plan that deletes or replaces an object included.
2. The PC runs that plan daily through the timer `dev.mise.github-check-daily` and opens an item on platform's board when
   it and its repeat end other than 0; [the reference](../github-settings.md), GH-10 to GH-16, says when, and what it does
   not see.

## Fix

A plan that fails a condition of the root is fixed at its cause first (switch CodeQL default setup off, or declare or
list the repository), then planned again.

1. An agent, in a clean checkout at `origin/main`: `scripts/apply_opentofu.sh github --apply`. It applies the plan
   of that same run.
2. An agent: `scripts/apply_opentofu.sh github`. It exits 0.

Rollback: a pull request that undoes the change, then steps 1 and 2. A removal follows
[the GitHub settings reference](../github-settings.md), since a plan that deletes is refused.

## Escalate

Exit 1 naming addresses, or a change no landed commit explains: stop and ask the operator.
