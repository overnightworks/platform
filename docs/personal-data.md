# Personal data

Reader: the head who writes or checks a privacy text, and a lane that touches a log, a store, a backup, LiteLLM's pod,
its front or its egress, or the speech service.

## Pod logs

Ruled by the operator.

- PD-1: The pod-log parts (`host/pod-logs/`) keep every pod log line at most 30 days, as the apps' privacy texts promise:
  `pod-logs.conf` in `/etc/tmpfiles.d/` deletes each file under `/var/log/pods` 28 days after its creation, with its
  emptied directories, and every `.gz` and `.tmp` in each container directory whatever its age, since the kubelet makes
  none and a copy's creation time is younger than its lines; `pod-logs-clean.timer` and `.service` in
  `/etc/systemd/system/` run that clean daily by the wall clock and after boot, then `scripts/check_pod_logs.sh` as
  `/usr/local/sbin/check-pod-logs`; `container-log-max-files=2` in `host/k3s/config.yaml` keeps the kubelet from
  compressing a rotated file.

The promise: [allgemein](../infrastructure/legal/sections/allgemein/datenschutz.html#server-protokolle),
[keycloak](../infrastructure/legal/sections/keycloak/datenschutz.html#anmeldung),
[speech](../infrastructure/legal/sections/speech/datenschutz.html#sprachdienst),
[hopin](../infrastructure/legal/app-texts/hopin/datenschutz.html#hopin-protokolle),
[skat](../infrastructure/legal/app-texts/skat/datenschutz.html#skat-protokolle).

## Loki (`infrastructure/loki/`)

Ruled by the operator.

- PD-2: `limits_config.retention_period` of 28 days with the compactor's retention on is the one rule for Loki's copy of every
  line, which the privacy texts promise gone before 30 days; the compactor runs at start, so a PC that was off deletes
  shortly after its next start.

The promise: [allgemein](../infrastructure/legal/sections/allgemein/datenschutz.html#server-protokolle),
[keycloak](../infrastructure/legal/sections/keycloak/datenschutz.html#anmeldung),
[speech](../infrastructure/legal/sections/speech/datenschutz.html#sprachdienst).

## The backup component (`infrastructure/postgres/backup/`)

Ruled by the operator.

- PD-3: Its Schedule runs a weekly backup (Sunday 03:00, prune keeping 4 weekly and 3 monthly, a monthly `check`) of
  `pg_dump --format=custom` into `backup-repository`, the URL the including layer sets in the ConfigMap `postgres`; a
  PodConfig gives k8up's Job pods the fields `restricted` requires; and the CronJob `restore-test` restores the latest
  snapshot into a throwaway server each month, on the 1st at 05:00 UTC, bounded to an hour, and fails without a snapshot
  or on an empty first key table. A declared bucket's objects are in the same snapshots as the dump, so a deleted object stays in them up to about three months. Where a layer declares its bucket, the restore test also reads at most one object of the latest snapshot and its live copy, the latter with the backup's read-only key, compares their sha256 inside its own pod and prints neither name nor content. While `mise run db:load-dump` restores a declared bucket, the loader Pod `db-load-snapshot` holds that bucket's objects of the loaded snapshot in its emptyDir for the load only; the emptyDir goes with the loader Pod, which every exit of the load deletes; after a kill it goes with the next run of the command, the runbook's `kubectl delete pod` line or the Pod's 6-hour deadline.

The promise: [keycloak](../infrastructure/legal/sections/keycloak/datenschutz.html#anmeldung),
[litellm](../infrastructure/legal/sections/litellm/datenschutz.html#agent-dienst).

## LiteLLM, its front `litellm-front` and its egress `agent-egress` (`infrastructure/litellm/`)

Ruled by the operator: PD-4, PD-6 and PD-7; decided by the head: PD-5, PD-14, PD-15 and PD-16.

- PD-4: LiteLLM, one pod with `Recreate` at uid 1000 with a read-only root, reads its master and provider keys from the Secret
  `litellm` and builds `DATABASE_URL` from the Secret `postgres`, both from `platform-secrets`, and does not start unless
  each key and the password is one non-empty printable line and the password URL-safe; it starts with core dumps off,
  admits only the front and sends only to cluster DNS, its Postgres and agent-egress, which its `hostAliases` name for the
  provider hosts at the fixed ClusterIP of agent-egress's Service, in k3s's default service CIDR.

The promise: [litellm](../infrastructure/legal/sections/litellm/datenschutz.html#agent-dienst).

- PD-5: The front, a Traefik on port 4000, admits only the namespaces `hopin`, `personas`, `presentator`, `songmaker` and
  `gatus` and passes only `POST /v1/chat/completions`, `POST /v1/images/generations`, `GET /v1/models` and
  `GET /v1/model/info` without a query string.

The promise: [litellm](../infrastructure/legal/sections/litellm/datenschutz.html#agent-dienst).

- PD-14: The front's access line, one JSON line per request on the pod's standard output, holds `StartUTC`, `ClientHost` (the
  calling pod's address), `RequestMethod`, `RouterName`, `ServiceName`, both statuses and durations, and the caller's
  `trace_id` and `span_id`, with no header, path or query. Pod logs and Loki above bound it.

The promise: [litellm](../infrastructure/legal/sections/litellm/datenschutz.html#agent-dienst).

- PD-15: LiteLLM writes JSON error lines on its standard output only for a request a provider fails or that it refuses, at
  `LITELLM_LOG=ERROR` with message logging off, and none for a call that succeeds. The line for a call a provider fails
  holds the request's W3C `traceparent` trace id as `trace_id` (without a `traceparent` a generated opaque id); a refusal
  at LiteLLM's own key check (unknown key, budget spent, model not allowed) is written before it reads the `traceparent`
  and holds none. No line gains a content, key, fingerprint or end-user value of the call. Pod logs and Loki above bound
  it.

The promise: [litellm](../infrastructure/legal/sections/litellm/datenschutz.html#agent-dienst).

- PD-16: LiteLLM's own page, reached only through `litellm:ui` (OPS-40), reads the spend logs: each customer's spend under its
  id, for a person or an agent the `fp-` fingerprint, and rows with model, tokens, cost and key, never a prompt or reply.

The promise: [litellm](../infrastructure/legal/sections/litellm/datenschutz.html#agent-dienst).

- PD-6: agent-egress, a Traefik on 443 that admits only LiteLLM, passes TLS only for the SNIs of `egress-allowed.yml`, so
  nothing the copy of hal's data holds reaches other hosts; it sends only to cluster DNS and through `public-https`.

The promise: [litellm](../infrastructure/legal/sections/litellm/datenschutz.html#agent-dienst).

- PD-7: The CronJob `litellm-expire` runs at 04:00 UTC with `Forbid`, `backoffLimit` 0 and deletes in one statement,
  `expire.sql` (a ConfigMap), the daily person, tool and label rows dated more than 90 days before the database's UTC day,
  the tool rows last used before the moment 90 days before now, or created before it when never used, and the customer
  rows without a budget, without spend and without a daily row inside the period (a row on a budget of its own, an admin's
  or an agent's, stays); the period is no setting, as the privacy text states it.

The promise: [litellm](../infrastructure/legal/sections/litellm/datenschutz.html#agent-dienst).

## The speech service

Ruled by the operator.

- PD-8: `apps/speech/`: speech's two Deployments (the small image and the GPU image), Service, caller table
  (a ConfigMap) and NetworkPolicy, which admits port 8080 only from the namespaces `hopin`, `presentator` and `gatus`.

The promise: [speech](../infrastructure/legal/sections/speech/datenschutz.html#sprachdienst).

## The personas runner's memory (`apps/personas/`)

Decided by the head.

The runner keeps its agents' memory in the Postgres of the namespace `personas` (database and user `personas`), through
the `[memory]` table of `personas.toml`, in these tables:

- `kept_entries`: every line, view revision, call with its result and spoken sentence an agent's history took, and every
  line no turn was told, verbatim with the speaker's name, its app, place and visit, the time of its first read and, for a
  line or view, its party records by `people` id. Each entry also records, by `people` id (`derived_from`), whose words or
  views the request that yielded it held. The runner removes an entry 30 days after its time once the agent's
  history no longer holds it, once at its start and then every `sweep_minutes` (60 unless set); `memory erase` clears it
  too. `keep_days = 30` is stated in `personas.toml` so that a new default of a release does not change it.
- `people`: the account (issuer and subject) the party records of an agent's rows and answered turns name, one row per
  agent and account. A cut of the history, the sweep's age cut included, also deletes the accounts that only the rows
  and turns it deletes named; removing an entry of `kept_entries` after its 30 days deletes none, so an account only
  such an entry still named stays until `memory erase` clears the table, or until it is named again and a later cut
  frees it.
- `release_floor`: one row holding the oldest database revision a release may still run against, no personal data. A
  release below it refuses to start; the oldest release it admits is v2026.12.08.1.
- `read_marks`: for each place an agent read, its visit and the highest line number kept of it. A new visit replaces the
  mark; it stays across `memory erase` and the sweep.
- Four tables hold an agent's working state: `history_entries` (lines, table states, calls, spoken sentences, skills and
  tools it loaded), `answered_turns`, `agent_turns` and `agent_owner`. The sweep also removes history entries first read
  before `keep_days`, with the answered turns they ended. The cut past `history_bytes` and `memory erase` clear
  `history_entries`; `answered_turns` goes when the entries it told leave or at `memory erase`; `agent_turns` is
  overwritten by the next write; `agent_owner` is renewed at every takeover and every erase.
  `history_entries` is still written and cut, but no turn loads his history from it and the age cut no longer reads it;
  only `memory erase` deletes and counts it.
  An answered turn keeps its listeners in `answered_turns.listeners`: the persons and agents present at the place at its
  latest read, the agent himself apart, each by `people` id with its kind, null where unknown. They are deleted with the
  turn, and a person nothing names any more is freed by the same cut.

The runner reaches the public internet on TCP 443 alone, through the NetworkPolicy `public-https`, so no address of the
PC's network.

- PD-9: The Postgres admits only the namespace's own pods, and the runner sends to it alone of the platform's stores. The weekly
  backup of the component above copies the whole database, so every table above, into the repository `personas` on the
  rest server, so a row the runner removed stays in a backup until the prune drops that snapshot: 4 weekly and 3 monthly
  copies, up to about three months.

The promise: none yet; the privacy text for the runner is written at the pre-launch check.

## Keycloak's access line (`infrastructure/keycloak/`)

Decided by the head.

- PD-10: Keycloak writes its log as JSON to the pod log, so Pod logs and Loki above bound it. Each request leaves an access line
  whose message holds the method, the path without the query and the status (`%m %R %s`), and every log line of the
  request carries the caller's trace id at `mdc.traceId`, adopted from its `traceparent` header or made by Keycloak. The
  access line holds no query string, since `%R` omits it, and no duration.

The promise: [keycloak](../infrastructure/legal/sections/keycloak/datenschutz.html#anmeldung).

## A person's light or dark (`infrastructure/keycloak/`)

Ruled by the operator.

- PD-19: A person's choice of light or dark lives with their account; every app may read and write it.

The promise: none yet; the privacy text is written at the pre-launch check.

## Who says yes to agents (`infrastructure/people-sharing/`)

Decided by the head.

`people-sharing` reads the realm every 5 seconds through a client of its own. Its one admin role,
realm-management's `view-users`, opens every account's profile, groups, roles, sessions with IP address, linked logins,
consents and credential metadata, never a password. The poll asks only for the accounts whose choice is yes and for the
members of `/agents`, and keeps their ids and flags in memory. The wired readers get the ids and no name, so each learns
every listed account's id and flags. Each read leaves access lines of Keycloak, about 70,000 a day in Loki, an accepted
cost, and none holds a `sub`.

- PD-17: `people-sharing` holds `view-users` as its one admin role, serves only the wired readers, writes no copy of the
  list to disk and logs only counts.

The promise: none yet; the privacy text is written at the pre-launch check.

## The ingress's access line (`infrastructure/traefik/`)

Decided by the head.

- PD-13: Traefik, the ingress, writes its general log and one access line per request as JSON to the pod log, so Pod logs and
  Loki above bound them. The access line holds `StartUTC`, `RequestMethod`, `RouterName`, `ServiceName`,
  `DownstreamStatus`, `Duration`, `trace_id`, `span_id` and the client's address as `request_Cf-Connecting-Ip`, the header
  Cloudflare sets and the only one kept. It holds no path, no query, no `X-Forwarded-For` chain and no other header, and
  no `sub`, which only the app's own line carries. It shares its `trace_id` with the app's line for the same request: the
  caller's `traceparent` adopted, or one Traefik made. The routers Traefik answers itself, the kubelet's probes and
  Prometheus's scrape leave lines too, the probes without an address. Tracing samples no request of its own and exports
  nothing: a span that a client's sampled `traceparent` starts stays in the pod's memory until the exporter's queue drops
  it, and no span leaves the pod.

The promise: [allgemein](../infrastructure/legal/sections/allgemein/datenschutz.html#server-protokolle).

## The read-only role (`infrastructure/postgres/scripts/reader_role.sh`)

Decided by the head.

- PD-11: A delegated agent reads an app's Postgres only through `mise run db:read <namespace>`, which runs the SQL on its stdin
  as the role `reader`, declared at every start of the Postgres container with no password and no right but
  `pg_read_all_data`'s, so only `kubectl exec` reaches it. The role reads every table of the database, Keycloak's signing
  keys and LiteLLM's hashed keys included, and is refused the writes, objects, switches to read-write, sequence steps,
  programs and shell escapes that `tests/postgres/reader_refuses_the_listed_writes_and_returns_at_start.sh` lists. What it
  reads and passes on is the operator's rule, which the role does not enforce: only the rows and columns needed, never
  secrets, credentials, session data or user content, and counts and identifiers as evidence.

The promise: none.

## The count of log events (`scripts/logs_count.sh`)

Decided by the head.

- PD-12: A delegated agent reads live log events only through `mise run logs:count <namespace> --from <time> --to <time> <event>`,
  which asks Loki's instant query endpoint through the API server's Service proxy, with one fixed GET, for aggregating
  metric queries over the lines of one named event, and prints only numbers and code values from a `vector` result. A group
  or `--where` value passes only as 1 to 40 characters of `A-Za-z0-9._:/+-`; Loki buckets any other under `other` and a
  missing one under `absent` before it aggregates, so no line and no other value leaves Loki. The command refuses by name,
  in every option, the stream labels, the fields of class `person` in logline's `shared_fields` (`sub`, `ip`), its
  `denied_field_names` and the names ending in one of its `denied_field_suffixes`, read from logline's `standard.json` at
  `LOGLINE_TAG`, and a `--by` field of more than 20 values in the window. It is a tripwire, an aid for a cooperative agent:
  its contract is the cases of `tests/loki/logs_count_prints_only_counts_and_codes_of_named_events.sh`, and the boundary
  against a non-cooperative agent is the operator's account on the PC, whose kubeconfig reads every line. That it sends only
  the one GET and prints only from a `vector` result holds in the script and its review, not in a cell case. What it
  reads and passes on is the operator's rule: counts and identifiers as evidence, never secrets, credentials, session data or user
  content. A secret of code shape under a field name on no list, in a field of at most 20 values, still prints.

The promise: none.
