# Operations

Reader: the operator, and a lane that touches a key's check, an alert, a check, a page, Grafana, a
scrape job, the PC's disk, Board's messenger, the AI budgets or the live check.

## The key check (`scripts/keys_check.sh`)

Decided by the head: OPS-27 to OPS-39, OPS-56 to OPS-60, OPS-64, OPS-65 and OPS-87 to OPS-95.

- OPS-27: `mise run keys:check` runs as the operator's user on the PC, without a model, and checks each key of
  `scripts/keys_check.yaml`, issued outside the cluster or on the PC, at its issuer or through its consumer. It takes
  no key names.

- OPS-28: A row holds the key's name, issuer, verify kind, use, step, and where its value lies (a task's file or a
  registry Secret) or the GitRepository that uses it.

- OPS-29: A kind that sends a value fixes the issuer's host in the script, so no row names one.

- OPS-30: A sent value passes from its file or kubectl through a shell variable to curl's standard input only: no
  argument, environment, file, step, output or trace holds it. Each key prints its name and one outcome.

- OPS-31: `ok`: the issuer accepts the key and it is not within 30 days of the end date the issuer names; a key whose issuer
  names none is ok while active.

- OPS-32: Cloudflare's token verify gives `status` and `expires_on`; no date is typed by hand.

- OPS-33: `red`, with its reason: the issuer refuses the key or reports it not active, its end date is within 30 days, its
  file is missing, empty or unreadable, or its value is empty or holds a non-token character.

- OPS-34: For a red key the run opens one step item on `overnightworks/platform` through aco's `step` tool, whose title,
  step line and paste the row fixes and whose purpose names the reason.

- OPS-35: Unless an item of that title is open, with or without its step; then it writes nothing, so a repeated run opens no
  second item.

- OPS-36: The step appears in the operator's inbox. The exit is 0.

- OPS-37: `not checked`, with its reason: the issuer did not answer within 20 seconds, answered any HTTP status but 200, 401
  or 403, or answered no verdict, or the task that names the key's file failed.

- OPS-38: The run opens no step and exits 1.

- OPS-39: A failed lookup of the board or a refusal of aco's `step` tool also exits 1, naming the key's step.

- OPS-93: `platform-secrets-deploy-key`, with which Flux reads platform-secrets, is checked through its consumer: its
  kind, `flux-git-source`, reads with kubectl the Ready condition of the GitRepository `flux-system/platform-secrets`,
  within 20 seconds, and reads no Secret. `ok`: Ready is True.

- OPS-94: `red`: Ready is False and its message holds `unable to authenticate` (GitHub refuses the key) or its reason is
  `AuthenticationFailed` (the Secret is missing or unusable). Its paste is `cd ~/git/platform && mise run
  bootstrap:secrets`.

- OPS-95: `not checked`: Ready is False for anything else (a timeout, DNS, the host key), where the reason's code is
  printed and never the message; Ready is Unknown or missing; or kubectl cannot read the GitRepository.

- OPS-56: `ghcr-pull`, the token that pulls the apps' private images, is read from `hopin`'s copy of the Secret `ghcr-pull`
  through kubectl: the password of its `ghcr.io` entry. Every copy is the one Secret platform-secrets serves.

- OPS-57: Its kind, `github-registry-token`, fixes `api.github.com`, which curl asks once with the value on its standard
  input. The key is `ok` on HTTP 200 with no end date or one beyond 30 days.

- OPS-58: The end date is the response header `GitHub-Authentication-Token-Expiration`, which GitHub sends for a token that
  has one; no date is typed by hand.

- OPS-59: `red`: GitHub answers 401, the end date is within 30 days, or the Secret holds no token. Its paste is
  `cd ~/git/platform-secrets && mise run secrets:renew-registry ghcr.io`, one paste that ends in an open pull request in
  platform-secrets.

- OPS-60: `not checked`: kubectl cannot read the Secret, GitHub did not answer, answered a status but 200 or 401 (a 403
  or 429 is a rate limit as often as a refusal) or names an end date that is no date.

- OPS-64: The PC's user manager runs the check daily: the timer `dev.mise.keys-check-daily` (`daily`, `persistent`, so a day
  the PC missed runs at its next boot or resume) starts the service `dev.mise.keys-check`, which runs `mise run keys:check`.

- OPS-65: The service is a oneshot that no apply starts, so a run that ends 1 is a failed unit, which `systemctl --user
  --failed` lists; `journalctl --user -u dev.mise.keys-check` holds each run's names and outcomes.

- OPS-87: Every run of `keys:check` writes the key page, an HTML file of mode 0600, at the path `mise run keys:page-file`
  prints, and prints its file link.

- OPS-88: The page holds per key what it is for, where it is held, its issuer and its renewal paste, and no key value.

- OPS-89: Then it holds the master keys: the text of the one plaintext file `~/git/platform-secrets/docs/master-keys.md`,
  which the operator writes, naming accounts and never a value. This run never writes it.

- OPS-90: A master-key file that is missing, empty or unreadable is named on the page, and the run fails nothing for it.

- OPS-91: The page ends with the day (UTC) and the outcome of the run, each key's included; the same table, master-key file,
  outcomes and day give the same bytes.

- OPS-92: A page that cannot be written is named on stderr and ends the run with 1, after every key was checked.

The page lies at `keys.html` in `~/.local/share/platform`, the directory `host:paths` protects, and replaces the earlier page
whole. Platform copies nothing in that directory off the PC.

The service runs in `~/git/platform` with its own `PATH` and `KUBECONFIG`. The operator's schedule is a drop-in of the timer:
`systemctl --user edit dev.mise.keys-check-daily.timer` with a `[Timer]` section, an empty `OnCalendar=` to drop `daily` and his own
`OnCalendar=`; a re-apply of `linux-systemd-units` rewrites and removes only the unit files, so the `.d` directory stays.
`gh`'s token lies in the login keyring, which a run before he signs in after a boot cannot open: it ends 1 naming the step
that failed, never silent. A check that stopped running signals nothing until alerting is taken up.

## The status page (`infrastructure/gatus/`)

Ruled by the operator: OPS-2 and OPS-3; decided by the head: OPS-17.

- OPS-2: `mise run gatus:open` forwards `127.0.0.1` at a free local port kubectl chooses to the port of Gatus's Service and
  prints the address of the status page once kubectl listens, none when the forward fails, which exits non-zero; the page
  has no other way in.

- OPS-3: Its own NetworkPolicies admit one sender, Prometheus' server, to its port for the scrape of `/metrics`: any other pod gets no
  answer, and `mise run gatus:open` forwards `127.0.0.1` to its Service at a free port and prints the address, the only way
  for a person to the page.

- OPS-17: Prometheus scrapes Gatus' results, and `AiGatewayProbeFailing` mails once when the `litellm` endpoint, the AI gateway's
  front, fails its probe for 10 minutes, and again when it resolves. The probe is healthy only on the front's 401 for a call
  without a key, so a front or LiteLLM that answers 5xx, times out or refuses the connection fails it; a provider's refusal of
  one model reaches the caller as that call's answer and fails nothing here. A Gatus that stops answering is `TargetDown`'s.

The `tunnel` endpoint asks `cloudflared`'s `/ready` through its Service and is red while the platform is offline
(`docs/runbooks/take-the-platform-offline.md`) and on a real loss of the edge. No alert rule reads it, so an offline the
operator started mails nothing; the red endpoint is the reminder.

## Grafana

Ruled by the operator.

- OPS-4: `infrastructure/grafana/`: Grafana for Loki and Prometheus, in the Namespace `grafana` the layer owns, which enforces
  Pod Security `restricted`: one pod, its image `docker.io/grafana/grafana` at a digest, and no claim, Secret, Role or
  hook.

- OPS-5: The page has no login: anonymous access at the role Editor, the lowest that runs Explore, the login form and the initial
  admin off, since only `mise run grafana:open` opens it, which forwards `127.0.0.1` to the Service; so whoever can start
  that forward reads every line Loki holds.

- OPS-6: Update checks, analytics, the preinstall of plugins from grafana.com and Grafana's own alerting are off, so Alertmanager
  stays the one alert channel.

## Prometheus's scrape jobs (`infrastructure/prometheus/`)

Ruled by the operator.

- OPS-7: The job `flux-controllers` keeps only Pods in phase Running, since a finished Pod keeps a target that reads down, and a
  static job `alertmanager` scrapes Alertmanager, so `TargetDown` covers it. The job `songmaker` scrapes the web's `/metrics`
  with the bearer token of the Secret `songmaker-monitoring`, which holds the value of the key `songmaker_monitoring_token` of
  the Secret `songmaker`; the mount is optional, so a missing `songmaker-monitoring` shows as `TargetDown`, and `/metrics`
  answers 503 while `songmaker` lacks the key. Prometheus re-reads the token file on every scrape, but the web reads its
  settings once, so a rotated token is set in both Secrets and the web restarted. The job carries the labels of the web's
  Deployment, so a dead web mails `DeploymentUnavailable` and `TargetDown` only for a Ready web that refuses the scrape. Its
  alerts are `NoOnlineAceStepWorker`, silent while the Deployment `acestep-worker` stands at 0 replicas or is not Ready,
  `SongmakerJobFailure` and `SongmakerBackgroundLoopUnhealthy`.

The card has one user at a time because the PC holds one: `mise run gpu:use speech` stops `acestep-worker`, runs the
Deployment `speech-gpu` and waits until it is Ready, which takes minutes while it loads its models, then
stops the small `speech`; `mise run gpu:use songs` runs the small `speech` at two pods and waits until both are Ready,
stops `speech-gpu` and waits until its pod is gone, then runs `acestep-worker` and waits until it is Ready.
The Service `speech` reaches whichever speech Deployment is Ready, so its callers' URL stays, yet the GPU
image offers other voices and a different hearing model than the small one, so a caller that names a voice follows the
switch. The two small pods let a rollout or a drain leave one serving; the GPU image runs at one, since the card is one.
Git names no replica count for these three Deployments, so Flux keeps the choice, and a Deployment applied afresh runs
one small pod until the first `gpu:use songs` or the first GPU release.

A speech GPU release keeps speech answering while speech holds the card. `speech-gpu` rolls with `Recreate`, since
the one card admits no second pod, so a roll would leave the Service without a Ready pod for the pull and the start
(37 minutes and up to 10 more). The layer `speech-bridge` holds the Job `bridge`, which `speech` waits for:
with the GPU image at one pod and not yet at the release's image, it raises the small image from none to one pod and waits
until it is Ready, so the old GPU pod stops only after that. The Job `settle` of `speech` waits until the new GPU
pod is Ready and lowers the small image to none again, the count `gpu:use speech` leaves. Both Jobs carry the release's GPU
ref, so a new release re-runs them, and their scales name the count they expect, so a count that `gpu:use` set meanwhile
is kept: with the GPU image at none (songmaker holds the card, or it is free) they change nothing, and the next
`gpu:use speech` pulls the new image inside its own wait. A first apply leaves the counts at Kubernetes' default; the
first GPU release or the first `gpu:use` sets them, the release by lowering the small image once the GPU pod is Ready.
While a roll runs, the small image answers a retryable 503 to a caller that names a voice only the GPU image offers and
live hearing sessions close and reconnect. The head lands no GPU release inside a `gpu:use` window: `gpu:use speech`
scales the small image to none without a precondition, which would stop the bridge before the roll.

A `bridge` that fails (a small pod that does not turn Ready within 11 minutes, or a count that moved under three scales)
leaves `speech-bridge` not Ready and `speech` applying nothing, so the old GPU pod keeps serving and the
small image stays raised; it mails `KustomizationNotReady` after 15 minutes. Read the Job's log and the small pod's events,
fix the cause, then delete the Job `bridge`, which Flux creates again at its next reconcile; or revert the release. Until
then no change of `speech` applies. A `settle` whose wait passes its deadline (21600 seconds) leaves
`speech` not Ready with the small pod still serving, and mails `KustomizationNotReady` and `DeploymentUnavailable`
for the GPU image: read the GPU pod's events (disk, card, pull); once it is Ready, delete the Job `settle`, whose run
lowers the small image, or run `gpu:use songs`, after which a run changes nothing. A `settle` whose `kubectl wait` is
refused (Forbidden, or an API server it cannot reach) fails at once and leaves the small image up: read the Job's log,
fix the cause, then delete the Job `settle`. A `settle` that finds the Job `bridge`
gone fails: wait until Flux created `bridge` again, then delete `settle`. A `settle` that finds a newer release pending in
the Job `bridge`, or a count that `gpu:use` set, ends at once and leaves the small image to the newer release's `settle`
or to `gpu:use`. Before the first GPU release, read on the node the free space of the image filesystem, which must hold the
new GPU image (about 12.6 GB) beside the old, and the allocatable memory less requests, which must hold the small pod's
2 GiB; otherwise the release waits.

`mise run gpu:use free` frees the card for a measurement window and gives it back by itself. It runs only while speech
holds the card (`acestep-worker` at 0, `speech-gpu` at 1) and refuses otherwise without a scale call. It arms the user
timer `gpu-use-return` for 60 minutes (a still armed one is stopped first, and an arm that fails refuses before any
scale), runs the small `speech` at two pods until both are Ready and stops `speech-gpu`, leaving `acestep-worker` at 0.
When the timer fires it runs the script's `return`, which runs `speech` only while `acestep-worker` stands at 0 and
either `speech-gpu` stands at 0, or a return or `free` stopped halfway: `speech-gpu` at 1, the small `speech` at its two
pods and the timer still armed. `gpu:use songs` stops an armed timer before its first scale, so a switch to songs that
stopped halfway with `speech-gpu` still at 1, which leaves the same counts, is left alone. Otherwise `return` says that
nothing returned, so it never takes the card from songmaker and never restarts a voice already restored. A
`gpu:use songs` that fails inside a free window after stopping the timer leaves none, so nothing returns the card by
itself: `gpu:use speech` gives it back, as does `gpu:use return` while `acestep-worker` and `speech-gpu` both stand at 0.
`mise run gpu:use return` runs the timer's `return` at once and, once the voice is back, stops the timer, so that it
cannot end a later window; an agent runs it only for a window it freed itself. With an armed timer, an early return that
failed before the voice was back leaves it armed, so running it again finishes it, as the timer's run does; without
one, `gpu:use speech` finishes it. A failed run of the
timer itself leaves none armed: the small `speech` stays at two pods until `gpu:use speech`.
The timer fires within a minute after its time; its journal is `journalctl --user -u gpu-use-return`, a failed return
shows in `systemctl --user --failed`. A reboot loses the timer, so the user unit `dev.mise.gpu-use-return-at-boot`
(journal: `journalctl --user -u dev.mise.gpu-use-return-at-boot`) runs `return` once at boot, after the API server
answers `/readyz`: after a reboot inside a window the voice comes back without anyone, and at every other boot it changes
nothing; a killed user manager loses the timer and leaves the voice small until `gpu:use return`, or `gpu:use speech` while `speech-gpu` stands at 1. The timer runs the
script at the path it was armed from, so run `free` from the main checkout.

## The PC's disk and its bounds (`host/disk/` and the user units of `mise.toml`)

Ruled by the operator: OPS-8 to OPS-11; decided by the head: OPS-12, OPS-61 to OPS-63, OPS-112 and OPS-113.

- OPS-8: `mise run disk` runs without sudo and prints what fills the disk of the home directory by size and name (named
  directories of `$HOME`, the rest of `$HOME`, and what lies outside it, which is Docker's `/var/lib/docker` and the
  system, since only root reads that), then Docker's own count when the daemon answers within 2 minutes, else one line
  saying it does not answer in time; from 85 % use it first prints a `WARNING` line on stderr, and it still exits 0.

- OPS-9: Docuum keeps `docker system df`'s Images line, which counts a shared layer once, at 100 GB, deleting images least
  recently used first, never one younger than a day, one a container uses, one tagged `previous`, a `-base` image or one
  of the vendor repositories its `--keep` flags name; its state is `~/.local/share/docuum/state.yml`, and an image it has
  never seen counts as last used at its creation.

- OPS-10: The tmpfiles line deletes a Codex session 30 days after the newest of its timestamps.

- OPS-11: `gtrash prune --day 30`, restricted to `~/.local/share/Trash`, deletes daily each Trash entry whose `.trashinfo`
  deletion date is older than 30 days, with that file, and leaves an entry without a `.trashinfo`, one whose `.trashinfo`
  it cannot read and the Trash of other mounts; the unit creates the home Trash first, since gtrash fails on a missing
  one.

- OPS-112: A second tmpfiles line deletes a file of Node's compile cache, `~/.cache/node-compile-cache`, 7 days after it
  was written, however recently it was read.

- OPS-113: uv's cache is emptied weekly without `--force`; a failed run is tried again after an hour, at most 3 times.

- OPS-12: Claude's sessions, Docker's volumes and its build cache (bounded by the bootstrap's `daemon.json`) are never cleaned here.

- OPS-61: `mise run host:paths` prints the host paths the platform owns, which marketplace's `/pc-tidy` never deletes
  or lies under: absolute, one per line, sorted, unique, nothing else on stdout.

- OPS-62: `host:paths` reads the live cluster: each PersistentVolume's `hostPath` and `local` path, each Pod's `hostPath`
  in every namespace and the local-path provisioner's roots; it adds k3s's data directory and `~/.local/share/platform`.

- OPS-63: `host:paths` exits non-zero, with the reason on stderr and nothing on stdout, when a read fails, the cluster
  lists no PersistentVolume and no Pod, or a path is not absolute.

The list is a floor: a CronJob's or Job's `hostPath` appears only while its Pod exists.

OPS-8 warns at 85 % because the kubelet's image garbage collection deletes app images from there.

A Backup or a seed of a claim layer's copies (`backup:now`, docs/app.md) refuses, before any sync, a copy that would leave
the staging volume less free than the kubelet's eviction line, which is the volume's size minus the node's allocatable
ephemeral storage: the kubelet's hard nodefs threshold plus any storage reservation, 5 % on the PC. It names the counts
and bytes in the stager's `stage: fit:` line and counts beside the `WARNING` of `mise run disk` at 85 %, which tells of
disk pressure in general. Since the line is the nodefs threshold, an imagefs threshold set above it in `host/k3s/config.yaml`
is not seen; a change of that file meets this sentence.

## Board's messenger (`board-messenger` in `mise.toml`)

`board-messenger`, the second command of overnightworks/board, keeps the PC's agent account Babbage reachable at Board
over an outbound connection. About every two minutes it also reads the operator's open cards through `aco mcp` and copies
them to Board, those of private repositories included. It runs as the user unit `dev.mise.board-messenger` at the
release Board's Component names. `mise run bootstrap:messenger` installs that release from its tag and lockfile into
`~/.local/share/platform/board/<release>`; it keeps that release and the one the installed unit runs, and starts
nothing. The units part (`scripts/bootstrap_pc.sh --only linux-systemd-units`) writes the unit and starts it.

The unit starts at boot without a login and starts again five minutes after it ended on a failure. The messenger waits
out every outage itself; a refusal, a broken setting or a defect ends it with a line in the journal. It reads its client
secret from `~/.config/aco/centre-client.secret` at each token mint, so the unit holds only the path; after a rotation
that file is written anew.

The copying needs on the PC `aco` v13.0.0 or newer in `~/.local/bin`, the login of `gh`, and aco's configuration and
state directories at their defaults below the home. Without `aco` the seat still stands; an older `aco` stops every
sweep. `gh`'s login lies in the desktop's keyring, which may be closed after a boot without a sign-in: a sweep that can
read no repository sends nothing, so Board keeps its cards, and the next sweep tries again.

After each Board release an agent on the PC, from a clean checkout of main, runs `mise run bootstrap:messenger`, then
`mise bootstrap linux systemd-units status`, then the units part, and records it in Board's release item. A unit that
`status` shows as not as declared, other than this one, is settled first, since the apply changes it too. Board and a
messenger one release apart work in both directions. A Board rolled back to a release without the command changes only
the Component: the task refuses that release, nobody applies the units part, and the running messenger stays ahead until
Board moves forward; a full bootstrap ends red at its last step until then.

- Journal: `journalctl --user -u dev.mise.board-messenger`. `messenger.started` names the release. `messenger.waiting`
  with its code and no later `messenger.resumed` is a wait that still runs: `http_401` is a token Board refuses, or a
  Board that cannot read the realm's keys; `http_503` is a Board without its first list. A stderr line about the token
  endpoint is a client or secret the realm refuses: stop the unit and report. "names no owner" is a missing
  `agent_owner`.
- The copying in the journal: `messenger.reported` is a report Board took, with the counts `waiting`, `incomplete`,
  `read` and `removed`. `messenger.sweep_stopped` is a sweep without such a report, and its code says why, for example
  `aco_missing`, `aco_too_old`, or `no_repository` when no repository could be read; Board's messenger owns the other
  codes. No line holds a card's text.
- Stop, the copying too: `systemctl --user stop dev.mise.board-messenger`; it stays stopped until the next boot or apply
  of the units part, and [remove a host part](runbooks/remove-a-host-part.md) ends it for good. Cards already at Board
  stay there while no report comes, and no shipped command deletes them; deleting them is a write to Board's live
  database, after a backup and with the operator's yes. A leaked secret: disable the client `agent-babbage`.

## AI budgets (`scripts/litellm_keys.sh`)

Ruled by the operator: OPS-13 to OPS-15, OPS-43, OPS-44, OPS-46 to OPS-49 and OPS-55; decided by the head: OPS-16, OPS-26, OPS-40 to OPS-42, OPS-45 and OPS-50 to OPS-54.

- OPS-13: `keys.yaml` is the table of the person budget, the agent budget and each app's budget, parallel limit and optional
  `prompt_caching`; a person has one budget for all apps together, and an agent has a budget of its own (below), so a
  talkative agent never spends what the people may. The ConfigMap `litellm-keys` carries it, without a hash suffix, as no pod reads it. A row's `prompt_caching` (a boolean, true
  when absent) is the key's `enable_prompt_caching`: LiteLLM marks the system text and the last message of the key's calls
  to Claude for the provider's prompt cache, and `false` leaves them unmarked. LiteLLM keeps the field in the key's
  metadata, where `litellm:keys` reads it back, and records the cache reads and writes of each call in its spend log row,
  so a key whose cache costs more than it saves is switched off here.

`mise run litellm:cache-probe <key file>` is the operator's live proof of that marking: it sends three streamed
rounds, whose long system text is new to each run and each of which adds one user message to the round before, with the
app key read from the file to the smallest text model under one test person, prints each round's usage counts and the
cache writes and reads LiteLLM's spend log holds for the key since the run began, and exits 1 unless round 1 wrote the
cache, each later round read at least what the round before cached and the log counts those reads. It writes the test
person's customer row and three spend log rows; `mise run litellm:cache-probe --remove` deletes the row.

A request that carries its own `cache_control` keeps only those marks on a caching key: LiteLLM adds none of its own.
The offline cell `tests/litellm/key_caching_marks_the_provider_request.sh` pins that for a marked history message together
with the top-level mark, and question 19 of `mise run litellm:gateway-probe` shows the write and the reads live.

Besides `text/sonnet`, `text/haiku` and `text/opus`, LiteLLM names `text/sonnet-medium`, `text/sonnet-low`,
`text/haiku-medium` and `text/haiku-low`: each is its family's model with Anthropic's effort set by `output_config` in
`litellm-config.yaml`, so an app tries one by its name alone; `text/sonnet-fast` and `text/haiku-fast` are sonnet and
haiku at effort low with thinking off. A request that names `reasoning_effort` gets LiteLLM's adaptive thinking at that
effort instead. A key lists the names it may use.

`mise run litellm:gateway-probe` is the operator's probe of what LiteLLM passes through to Anthropic, which a LiteLLM
bump lane runs again on the new version, since a bump changes it. It makes a key of its own with the master key (every
text name, a budget of 5 USD, prompt caching on, an alias new to each run) and sends synthetic requests under one test
person on the chat route and on `/v1/messages`, on `text/sonnet-medium` and `text/haiku-fast`: mid-conversation tool
changes, deferred tools and tool references, a tool result that mixes a text part with a tool reference (question 18, for
agents#1104 and agents#1089, on the chat route: the next reply must call the loaded tool with the run's token and use the
parameter only its definition names, or the billed prompt tokens must rise against the same result without the
reference), compaction and its replay, the `max_tokens: 0` keep-alive, the write split
by cache lifetime and a 1-hour mark, the time to the first token at 50k, 200k and 800k cached tokens, and the prices of
`/model/info`. It prints one line per question, route and model with the answer and the usage fields and statuses that
show it, never a reply body, and ends with the run's cost from the spend log. A second key with a budget of a millionth
of a dollar shows the budget on both routes. Both keys are deleted on every exit, a failure included. The run takes about
half an hour and spends at most the key's 5 USD, mostly on the 800k-token points, which come last since the budget can end
them: LiteLLM lets the call that crosses a budget run in full, so each 800k call is sent only when the spend log's cost so
far plus the call's worst case fits: the prefix counts as the size the point's last call showed plus 1000 tokens, and a
call without one as the most input tokens `/model/info` names for the model; the tokens the route's last call showed
cached count at the cache read price only when that call started less than 240 seconds before (the cache lives 5 minutes
from its last use), all others at the dearer of the input and cache write price, and the output at its 16 tokens. Else the
point answers "not run: the key's budget"; its cost is the sum of the spend log's successful rows, and the run ends 1 when the log lacks one. It writes the keys
until they are deleted, the test person's row and one spend log row per call; `mise run litellm:gateway-probe --remove`
deletes the row and any key a killed run left, on every page of the key list. `mise run litellm:gateway-probe --question 18`
runs that question alone, for a bump or a change of the agents' loading shape: the key and a plain request on its route,
then its four requests (a result with the reference and a control, on each model), a few cents; the key is deleted on
every exit as in a full run, and a number that does not run alone ends 1 before any key is made.
`mise run litellm:gateway-probe --question 4 --model <name> [--model <name> ...]` asks the deferred-tool question (questions 4
to 6 and 8, one flow) on the chat route for each named model, for a model an app uses that the full run does not ask; the
caller names the models, the probe reads no app's configuration, a name that is no text model `/v1/models` lists ends 1
before any key is made, as does a `--model` on any question other than 4, and without `--model` it asks the pair of the
full run. It sends seven requests per model, after one small calibration request per model on `/v1/messages`.

- OPS-14: `mise run litellm:keys [--plan]` makes the person budget (the id of `max_end_user_budget_id`), each agent's budget
  and each row's key follow the table, sending only differing fields, so a change of any field but the period keeps the period's reset.

- OPS-43: `max_budget` is written only when a budget or key is made, the table's amounts being starting amounts; the live ones
  are set in LiteLLM's page and come back with its database backup.

- OPS-44: `litellm:keys` prints the revision Flux applied to the table it read, which it refuses when absent or changed during
  the read, one line per field with old and new, and a count.

- OPS-45: Where an existing amount differs from the table's, `litellm:keys` prints both amounts and their count, as no change.

- OPS-46: `litellm:keys` refuses a table whose person budget, agent budget or a row's budget or parallel limit is no number, or
  a row's `prompt_caching` no boolean, naming the row.

- OPS-47: A row without a key is named with `run litellm:key <app>`, and `litellm:keys` ends 1 after the rest.

- OPS-48: A failed write stops the rest and names what was made, the failed write, whose outcome is unknown when its answer
  was lost, and what was not made.

- OPS-49: `--plan` writes nothing and exits 0 with no change, 2 with changes, 1 on a failure.

- OPS-54: `--plan` names no page-made budget or key.

- OPS-40: `mise run litellm:ui` forwards `service/litellm` to 127.0.0.1 at the Service's own port, opens `/ui`, prints the
  username and puts the password on the clipboard; Ctrl-C or one hour ends the forward; every end but SIGKILL clears
  the clipboard.

- OPS-41: `litellm:ui` refuses a busy port, a Deployment `litellm` that is not Available, and a `ui_username` or `ui_password` of the Secret
  `litellm` that is empty or longer than one line, before any forward starts or the clipboard is touched.

- OPS-42: The password reaches no screen or argument and no file but wl-copy's 0600 temporary file, unlinked once opened
  and emptied by the clear; the page signs in with its own `ui_username` and `ui_password`; the master key never
  enters a browser.

LiteLLM's page is reached by that task alone: no route of the front, no tunnel line, no Ingress and no NetworkPolicy passes it
(PD-5), and the Pod does not start unless each of the two keys is one printable line, which an agent put into
`platform-secrets` without seeing them. In the page the operator changes a budget row's amount and period and a key's
amount, and resets a key's spend, without a pull request or a deploy; it resets no customer's spend, since LiteLLM has no route for it (an agent's is
`litellm:reset-agent`). The key's form sends the key's metadata with its amount (read in the v1.106.6 dashboard source), so the
k3d cell drives that request and proves the key keeps `enable_prompt_caching`, its models, its routes, its period and its
parallel limit. `litellm:keys` keeps an amount set in the page for the person budget, an app key and an agent's budget
(OPS-43, OPS-26).

- OPS-26: Each member of the realm group `/agents` has its own LiteLLM budget, named by the agent's client id (`agent-leonardo`),
  with `agent_budget` USD per period; the personas key's own budget still bounds all its agents together. `litellm:keys`
  reads the members through kcadm as `litellm:admin` reads a person, makes the budget when it does not exist, sets its
  amount only then, so an amount set in LiteLLM's page stays, and corrects its period alone afterwards. It links the
  agent's customer row, under agent-runtime's `person_fingerprint` of the realm's issuer and the service account's id, to
  the budget by `/customer/new` or by `/customer/update` of `budget_id` alone, so spend and other fields stay; a budget or
  row made by hand is adopted: its amount stays and only a wrong period is corrected. A new member of `/agents` rides the
  person budget until the next run, and a departed agent's budget stays. `mise run litellm:reset-agent <agent>` zeroes one
  agent's spend of the period: it prints the spend, sends `POST /budget/update` with the budget's id and `budget_reset_at`
  now and nothing else, so LiteLLM's reset job (about every minute) zeroes the spend of the rows on that budget and
  moves the next reset to the first of the next month, and it reads the row every 10 seconds for 4 minutes until the
  budget's reset has moved, which shows the job ran, and prints the spend it read then: an agent answered again since the
  job has some. Nothing is written past LiteLLM, nothing restarts, and no other row changes; a name that is no member of
  `/agents`, an agent without a budget or one whose row is not on it is refused with nothing written. Each reset allows
  the agent another period's amount; a LiteLLM update re-runs the k3d cell that proves the job's behaviour.

- OPS-15: `mise run litellm:admin <username>` is the unlimited AI budget of one admin, through the same script: it reads the
  person as `keycloak:agent-owner` does (`scripts/keycloak_kcadm.sh`, whose kcadm diagnostics
  this command discards, since they can quote a URL with the person's id), the realm's issuer from the public discovery
  document and the group `/services/litellm/admin`, and LiteLLM's budget `litellm-admin` and customer row, all before the
  first write; it then writes and reads back, in this order, the budget (no limit, `1mo`, created or corrected), the
  membership and the customer row, which is `/customer/new` under agent-runtime's `person_fingerprint` of issuer and
  person id or `/customer/update` of `budget_id` alone, so spend and other fields stay.

- OPS-16: `mise run litellm:key <app> [--replace]` registers the value of the key `litellm_key` of the Secret `<app>` as the key
  of the table's row `<app>`, with the row's budget as its starting amount and its limits, read back.

- OPS-50: `litellm:key` prints `<app> made`, or `<app> unchanged` when the alias already holds that value. Another value under
  the alias is refused, changing nothing, and the refusal names `--replace`.

- OPS-51: With `--replace` the one key under the alias is deleted by its hash, which no other alias shares, and the Secret's
  value is registered; it prints `<app> replaced`.

- OPS-55: `--replace` registers the Secret's value with the replaced key's live amount.

- OPS-52: The alias holds no key between the two writes: a failure there says so (or that it may hold none or the new one,
  when an answer was lost), names the delete, and names the replaced key's amount.

- OPS-53: `--replace` finding no key under the alias is refused, changing nothing, as it has no amount to carry; the command
  without it makes the key with the table's starting amount, which the operator then sets in LiteLLM's page.

LiteLLM binds spend to a key, so a replaced key's spend does not carry over and the app's period starts anew.

## The live check (`scripts/live_check.sh`)

Ruled by the operator: OPS-18; decided by the head: OPS-19 to OPS-25, OPS-66 to OPS-86, OPS-105 to OPS-111 and OPS-114 to OPS-122.

`mise run live:check <app>` checks that a person can sign in to the app on the live stack, through one test person that
`infrastructure/keycloak/realm.yaml` declares disabled and with no credential, and that no other part of the platform
uses. It is in `/apps/board`, `/apps/hopin`, `/apps/presentator`, `/apps/skat`, `/apps/songmaker` and one service group,
speech's `/services/speech-service`, since a journey's hearing goes to speech under its token, and in no other group.
The apps are hopin, skat, board, presentator and songmaker, the table in `scripts/live_check_apps.sh`. The command runs
on the operator's PC, never from CI, since CI holds no route and no kubeconfig to the PC's API server; CI proves it
against a fake `kubectl` and a fake `curl` (`tests/keycloak/live_check_leaves_the_person_disabled_on_every_exit.sh`,
and for signals and a closed terminal `tests/keycloak/live_check_cleans_up_at_every_signal_and_a_closed_terminal.sh`) and
the realm entry and Keycloak's form step on k3d. Each app's own routes are proven only by a live run.

- OPS-18: The command keeps the test password from cooperative agents only; the boundary that stops a non-cooperative one is the
  operator's account on the PC: every agent inside it already administers Keycloak, so the password adds no reach it
  lacks, and the password never leaves it.

- OPS-19: One run at a time: a second is refused before it reads or writes anything, as is a missing or unknown app, which prints
  the usage and the table's app names. A run refuses, with no write, a person whose live groups differ from the file's
  (for example before config-cli applied a landing), naming
  the remedy: wait for the apply, or remove the membership the file does not declare. Otherwise it clears the person's
  failed sign-ins, enables it with no required action in one write (config-cli's first create adds the realm's default action,
  which this write clears), sets a random hex password through kcadm on stdin and signs in without a browser through the
  app's start route, Keycloak's form (the password on curl's stdin, a URL that carries a code in a curl option file), the
  callback and the session. The password lives in the command's memory only: no file,
  argument, environment or output holds it, and no output holds a cookie, a code or a page.

- OPS-114: Every host of an app serves `/auth/start` and the session route `/auth/session`, which answers 204 to a session
  that admits and 401 otherwise; the app's own host serves the sign-out, `/logout`.

- OPS-115: A sign-in whose session route answers anything but 204 is red.

- OPS-116: In the sign-in tier, an app whose client declares a `backchannel.logout.url` is sent one POST, with no cookie,
  from outside the cluster to `https://<its base host>/auth/backchannel-logout`, which must answer Cloudflare's block at
  the edge.

- OPS-117: That block is a 403 with a cf-ray header, as `docs/cloudflare-zone.md`'s edge probe describes; any other answer
  is red with step=`backchannel-refusal`.

- OPS-118: An app whose client redirects to a second host (the origins of its `redirectUris`, at most two, checked before
  the first write) is then signed in at that host too.

- OPS-119: That sign-in uses Keycloak's single sign-on with the jar's cookies and no second form: the host's start route,
  Keycloak's 302 to the host's own callback, the callback, and the host's own session route.

- OPS-120: The session route's 204 proves the second host's gate accepted the session. Its codes and step carry its first
  DNS label (`presentator-talk-start`, `-sso`, `-callback`, `-account`).

- OPS-20: On every exit it can trap (success, error, HUP, INT, TERM, a closed terminal) one cleanup signs out at every app
  whose cookie jar exists.

- OPS-106: Every call ends within 20 seconds; one to the cluster has a process group of its own, so a signal to the
  command cuts no write under way there, and the cleanup ignores further signals.

- OPS-107: After a signal the run says `interrupted; signing the person out and disabling it`, or `interrupted` where it
  had not touched the person, once the call under way ends.

- OPS-108: After a second Ctrl-C the prompt is back while the cleanup runs on, and after a Ctrl-C `mise run` answers 130.

- OPS-66: The sign-out is the app's `POST /logout` with its `Origin`, read back by its session route answering 401.

- OPS-67: An app that declares a `backchannel.logout.url` is signed in at its base host a second time, in a jar of its
  own (`again-start`, `again-login-page`, `again-sign-in-form`, `again-callback`, `again-account`). Only the sign-in
  tier does this.

- OPS-68: The trap then ends the person's Keycloak sessions and reads the app's session route back as 401
  (`realm-logout=ended`, `account-after-realm-logout=401`; the step `realm-logout` or `account-after-realm-logout` when
  it fails), which only Keycloak's back-channel call into the app can cause.

- OPS-69: It ends the person's Keycloak sessions again and reads the session route of a second host back as 401, as that
  session ends through the back-channel of that call.

- OPS-70: A host that does not answer 401 is `step=<label>-sign-out` when no step is set, and `may remain` names the
  person's `<label>` session.

- OPS-71: It deletes every password credential, disables the person, reads each back and deletes the cookie jar. Each
  step runs whatever an earlier one did.

- OPS-109: The write that enables or disables the person sends only `enabled` and the empty `requiredActions`, and
  Keycloak keeps what it leaves out, so it needs no read of the person.

- OPS-72: A step that fails makes the run exit 1 and names what may remain.

- OPS-73: An exit it cannot trap (SIGKILL, power loss, in the journeys tier the kill of probe-run's cap) leaves the
  person enabled with a credential, its sessions and the 0600 cookie jar `cookies-<app>` in
  `$XDG_RUNTIME_DIR/live-check`; the password died with the process.

- OPS-74: kcadm signs in on every call and writes no sign-in file in Keycloak's container, so no exit leaves one there;
  what OPS-73 names stays inside OPS-18's boundary.

- OPS-75: The next run, for any app, finds such a jar first and cleans it the same way, signing out at that app with the
  codes of the result line carrying its name (`skat-sign-out=… skat-account-after=…`).

- OPS-76: The run exits 0 when green, 1 when red and 3 when skipped, after the cleanup and with no other write.

- OPS-77: Skipped is the app's Deployment not being Available, or for the journeys tier the load gate's timeout or the
  app's exit 3 (OPS-25).

- OPS-78: A run whose lock another run holds reads and writes nothing, prints the result `refused` and exits 4.

- OPS-79: A red result line ends with `step=<step>` while the sign-in was under way: `start`, `login-page`,
  `sign-in-form`, `callback`, `account`, or `sign-out` once it passed.

- OPS-80: A step of the cleanup never replaces one already named, and the names that may remain survive a failed first
  cleanup.

- OPS-81: At a second host the step carries its label before it: `start`, `sso`, `callback`, `account` or `sign-out`. For
  the back-channel proof it is `backchannel-refusal`, `again-<step>` of the second sign-in, `realm-logout` or
  `account-after-realm-logout`.

- OPS-21: A realm apply during a run disables the person, so that run is red and a rerun is green.

- OPS-82: A rollout of the app during a run may end its session, so that run is red too, while presentator's and skat's
  sessions live in their Postgres and survive their two `RollingUpdate` pods.

- OPS-83: A run that starts while the Deployment is not Available is skipped, and one that starts after a rollout
  finished is not.

- OPS-84: A sign-out that fails, or a lost jar (power loss, a reboot, a cleared runtime directory), when Keycloak's
  back-channel finds no pod either, leaves the person's session row in that app until its own session lifetime.

- OPS-85: Hopin, board and songmaker roll out by `Recreate`, so Keycloak's back-channel finds no pod during a rollout.

- OPS-86: The person has no credential by then, and its account row in each app's database is that app's own data and
  stays.

- OPS-22: `mise run live:report sign-in [<app>]` (`scripts/live_check_report.sh`) is the way a result reaches anyone, for every
  app of the command's table when none is named; `mise run live:report nightly` is the timer's run, which takes no app,
  waits as OPS-24 says and then reports every app the same way. It takes `$XDG_RUNTIME_DIR/live-check/report.lock`, waiting up to 60
  minutes, and exits 4 with `refused: another live:report is running; nothing ran` when it is still held. For each app it
  runs `mise run live:check <app>`; exit 4 of the command is its lock being held, which the report polls for up to 30
  minutes per app and never pushes red (an app whose lock is held that long is reported `skipped reason=command-busy`,
  with nothing pushed or opened, and the report exits 4 after the other apps), and a red or skipped run is repeated once
  after 10 minutes. A final green is pushed as `success=true`; a final red as `success=false` with the codes and the names
  that may remain as its error, followed by one item `live:check <app> red after a rerun` at `overnightworks/<app>`,
  unless an item of that exact title is open. The item holds the date, the result line, the failing step, whether the step
  is the app's (`start`, `callback`, `account`, `sign-out`) or the cause sits at platform (`login-page`, `sign-in-form`, a
  refusal of Keycloak or the stack, or a name that may remain other than the person's session at the app itself), and the
  command to reproduce; the app's head closes it after a green. An app skipped twice gets no push and no item. While the
  Kustomization `tunnel` is suspended, which `mise run offline` does, the report checks before each attempt, push and item
  and then prints `<app> skipped reason=offline`; a suspend it cannot read counts as online and says so. The push goes
  through a loopback forward to the Service `gatus` (the one `gatus:open` uses), three tries over two minutes, with the
  token of the Secret `gatus-push` on curl's stdin only; the item is opened with the operator's `gh` login on the PC and
  does not depend on the push. A failed push or item prints its name and, for gh, its exit code, never the body, and makes
  the report exit 1. Every kubectl and gh call except the forward is cut after 20 seconds. A TERM ends the report with 143
  and pushes no red, opens no item and leaves no forward for the apps not finished. A check that ends without a result line is
  reported, in the report line and in the item's Result line, as `<app> ended with exit <n> and no result line, last output: <last line>`,
  with the check's own exit code and its last output line, which is left out when the check printed nothing.

- OPS-23: Each app of the table has a Gatus row of the group `live-check`, named `<app> sign-in`, which takes a push with the token
  (a wrong token answers 401, an unknown row 404) and shows its first result after its first push. `LiveCheckRed` fires for a
  row whose last result in 30 days is red for 5 minutes, which a restart of Gatus does not end; the next green push resolves
  it. Its alerts, and those of `LiveCheckMissed`, take the route that groups by alertname, so reds that arrive together give
  one mail listing each row and a red that joins them, or a row that turns green, gives one more at the next group interval;
  the mail's text lists the rows still red under `firing:` and those that turned green under `resolved:`, one per line, as it
  does for every other alert.

- OPS-24: The PC's user manager runs the nightly report: the timer `dev.mise.live-check-nightly` starts the service
  `dev.mise.live-check`, which runs `mise run live:report nightly` in `~/git/platform` with its own `PATH` (mise's directory first, then
  `/etc/environment`'s, as a run at boot starts before the user manager has one), every day at 01:30 UTC (02:30 CET,
  03:30 CEST, before `litellm-expire` at 04:00 UTC); `persistent` runs a night the PC missed at its next boot or resume. A
  PC that is off or asleep reports nothing, since Gatus, Prometheus and Alertmanager run on it. Before it takes the report
  lock, `nightly` waits up to 20 minutes, polling every 30 seconds, for the Deployment `keycloak/keycloak` to be Available
  (a read that fails counts as not Available, and an offline ends the wait), and then runs every app whatever it found; an
  app not yet Available is skipped by `live:check` and rerun. The service ends a run after 6 hours, a limit that only stops
  a stuck run well before the next night; the TERM leaves no false red, no item and no forward, the unit shows as failed
  and the keys the run did not reach mail through `LiveCheckMissed`. `systemctl --user --failed` lists a failed run and
  `journalctl --user -u dev.mise.live-check` holds its result and push lines. `LiveCheckMissed` fires one alert per key of
  the group `live-check` whose counter `gatus_results_total` has not risen in 36 hours, after an hour of `for`, with the
  summary `No live:check result for <row> in 36 hours`; the Gatus row keeps its last result and its time, which the mail
  reports. A key whose series is new within the window counts as fresh (its first push, the first push of a `success`
  value it never had and the first push after a restart of Gatus, which drops every series), and a gap of Prometheus'
  samples shorter than 3 hours changes nothing. A key seen under a Gatus that started within 39 hours counts as pushed, so
  a restart neither mails nor hides a miss, whenever the next push comes; a key pushed only in the first 3 hours after a
  Gatus start mails up to 3 hours late. The rule is silent while `tunnel` is suspended and for 36 hours after
  `mise run online`, so an offline raises nothing, and a key with no push in 30 days leaves it. Gatus' heartbeat for these
  rows stays off, because its misses would count in the same counter.

- OPS-25: `mise run live:check <app> --tier journeys --checkout <dir>` is the same live check with the app's own journeys run in
  the middle, handed a session and never the password; the contract with the app's command is `docs/app.md`, "Live
  journeys". The checkout is its caller's, which the command only reads, never prepares, changes or removes. It refuses, red
  with `step=checkout`, exit 1 and no write, a directory that is not the top of a git work tree whose `origin` names the
  table's `app_repository`, and one whose mise, under the drive's environment, lists no task `live:journeys`; an unknown
  tier, a checkout with the sign-in tier and the journeys tier without one print the usage. The sign-in, the drive and the
  trapped cleanup are the live check's drive under probe-run, since nothing is built or installed: the command calls
  itself once so probe-run's own load wait is the only wait and comes before the lock, the heal and the first write; CAP is
  1830 − K. The fourth argument is an aid for cooperative callers. Inside, after the
  lock, the heal deletes a leftover `storage-state-<app>.json` and signs out a jar whose marker `handed-over-<app>`
  remains as below; then comes OPS-19's sign-in. The jar is rewritten to the
  cookies of the app's hosts, so no Keycloak cookie stands in a file of the run during the drive, and the same cookies are
  written as Playwright's storage state, 0600 in the 0700 `$XDG_RUNTIME_DIR/live-check`, with the marker beside the jar; a
  jar line the conversion cannot read is red with `step=storage-state`. The app's task runs as `mise -C <checkout> run
  live:journeys --origin <origin> --storage-state <file>` in a session of its own (`setsid`), whose process group is the
  drive's, under `env -i` with `HOME`, a `PATH` of `/usr/bin:/bin` and `LANG` only, its stdin, stdout and stderr on
  `/dev/null` and the lock closed for it, so no output of the app reaches the command's, Gatus or an item. A systemd user
  scope cannot hold it: `systemd-run --user --scope` cannot reach the user manager from inside probe-run's pid namespace,
  and a transient service would leave probe-run's network namespace, which keeps Chromium free of `ERR_NETWORK_CHANGED`.
  The own session, the minimal environment and the jar without Keycloak's cookies are aids for cooperative code; the boundary is the operator's
  account, as for OPS-18. The storage-state file holds only the app's own cookies of this run and is valid only until the run
  signs out; the same boundary as the password's holds it. On every exit it can trap, the cleanup sends the drive's group
  a TERM and, after 30 seconds, a KILL, and reads back that no process of it lives (a listing it cannot read, or a process
  that outlives the KILL, is a process that may remain), signs out at the app with the jar as it is (a jar with its marker is only read, never rewritten) and
  reads the route with the very cookies handed over, which must answer 401, ends the person's Keycloak sessions,
  reads a second host's session with the same cookies, which must answer 401, and then deletes the file whatever the
  sign-out answered. That read-back proves the end of the session handed over; a session the app rotated during the journey
  ends through Keycloak's back-channel sign-out, which nothing reads back but a second host. An exit it
  cannot trap leaves the file, the jar and the marker, which the next run of any app deletes and signs out; every process
  of the drive, even one that left the group, ends with the run's namespace, which probe-run ends with its command. The app's exit 0 is green, 3 is skipped (exit 3) and 1 or any other is red with `step=journeys`, the code on the
  result line as `journeys=<n>`. A journeys run holds the
  command's lock from the gate's start to its end, at most K + CAP = 1830 seconds: the releasing head's sign-in gets exit 4
  and reruns after it (`docs/app.md`), and `live:report` polls for 30 minutes and then reports `skipped reason=command-busy`
  for a run that used its whole cap. Never from CI: a live proof drives it on the PC, and
  `tests/live-check/journeys_get_the_apps_cookies_in_a_file_deleted_on_every_exit.sh` proves the handoff against fakes.

- OPS-121: The route that the journeys cleanup reads with the handed-over cookies is each app host's session route,
  `/auth/session`, which must answer 401.

- OPS-122: An app that clears the cookie and keeps its session answers 204 there: the run is red with `step=sign-out` and
  `may remain` names the person's `<app>` session.

- OPS-110: A HUP, INT or TERM to the journeys command is passed to probe-run once. The command returns after the inner
  run's cleanup, with that run's exit status and result line alone where it said one.

- OPS-111: The gate's 75, the load staying high, exits 3 as `skipped reason=load`; any other status but the inner run's
  0, 1, 3 or 4 prints `red (gate=<status>)` and exits 1, save as OPS-110 says.

- OPS-105: The command calls itself as `probe-run -k 460 1370 scripts/live_check.sh … inside-gate <report>`: K, 460 seconds, is
  the call under way at probe-run's TERM, the cleanup's 18 calls of 20 seconds, two 20-second process listings and the
  40-second drive stop.
