# platform architecture

Reader: an engineer or agent who changes a layer, a boundary or who may reach what. It holds the parts and their
reasons. The contracts stand in the references `AGENTS.md` lists, the procedures in `docs/runbooks/`.

## 1. Context and Scope

The platform runs the operator's apps on one PC: k3s on one node, with Flux reconciling the whole state from Git. It
holds no app code. Outside it: the apps' repositories and their release path, GitHub, Cloudflare, the AI providers and
a mail provider.

```mermaid
flowchart LR
  visitor([Visitors and the operator]) -->|HTTPS| cloudflare[Cloudflare edge and zone]
  cloudflare -->|tunnel| platform[[platform: k3s on one PC]]
  app[App repositories] -->|release: attested image| ghcr[(ghcr.io)]
  app -->|pull request moving the app ref| github[GitHub: this repository]
  github -->|Flux fetches main| platform
  secrets[(platform-secrets, private)] -->|Flux fetches, sops decrypts| platform
  ghcr -->|image pull| platform
  platform -->|TLS to allowlisted hosts| ai[AI providers]
  platform -->|mail| mail[Mail provider]
  quality[quality: gate, release workflows] -.->|judges| github
```

Context: who and what talks to the platform. Sources: `clusters/pc/`, `infrastructure/cloudflared/config.yaml`,
`infrastructure/litellm/egress-allowed.yml`, `.github/workflows/ci.yml`.

Also here: the OpenTofu roots `src/opentofu/github` and `src/opentofu/cloudflare`, which declare the fleet's GitHub
settings and the zone's lookups, and `src/legal`, which validates the legal pages' sources.

## 2. Building Block View

The host parts (`host/`) hold k3s's config, Docker's engine from Ubuntu's archive with its `daemon.json`, NVIDIA's container toolkit from NVIDIA's apt source, the kubelet's crash-loop cap, the pod-log bounds, journald's retention, the inotify limits, a copy of containerd's container profile that an exit check ends, the tmpfiles rule that ages out Codex's session files
and the global git hook that runs quality. Flux's three controllers (source, kustomize, notification; no Helm controller) apply one Kustomization per
layer, listed in `clusters/pc/`. Each layer is a directory of manifests under `infrastructure/` or `apps/`. A base is
a directory a layer includes and that is no layer: `infrastructure/postgres`, `infrastructure/redis`,
`infrastructure/design` and `infrastructure/pull`.

```mermaid
flowchart TB
  subgraph pc[k3s on the PC]
    flux[Flux controllers]
    subgraph edge[Edge]
      tunnel[cloudflared] --> traefik[Traefik web]
    end
    traefik --> apps[apps: hopin, skat, board, songmaker, presentator; personas has no port]; apps --> speech[speech]
    traefik --> keycloak[Keycloak]
    apps --> sharing[people-sharing] --> keycloak
    traefik --> legal[legal pages]
    apps --> front[litellm-front] --> litellm[LiteLLM] --> egress[agent-egress]
    apps --> data[(Postgres per namespace, Redis, Garage)]
    keycloak --> data; litellm --> data
    data -->|k8up Backup| restserver[rest-server]
    gate[admission: form rule, app-attestations] -.->|judges every Pod| apps
    obs[Prometheus, Alertmanager, Loki, Alloy, Grafana, Gatus] -.->|scrape, read logs, probe| apps
  end
  egress -->|TLS passthrough| ai[AI providers]
```

Container: the layers and who sends to whom. Sources: the Kustomizations in `clusters/pc/` and each layer's
NetworkPolicies.

- Edge: `infrastructure/cloudflared` (the tunnel's lines, one host each) and `infrastructure/traefik`, whose file
  provider holds Keycloak's routers; hopin, skat, board, songmaker, presentator and the legal pages route by Ingress.
- Identity: `infrastructure/keycloak`, the realm `hallucinai` and master, applied by the Job `config-cli`, and
  `infrastructure/people-sharing`, which serves the apps the list of who says yes to agents, read from the realm
  (`docs/people-sharing.md`).
- AI: `infrastructure/litellm`, three parts: the gateway with keys and budgets in its Postgres, its front, and
  `agent-egress`, the one path to the providers. `apps/speech` runs a CPU Deployment and a GPU one behind one
  Service, and its layer `speech-bridge` holds the Job that raises the CPU Deployment before a GPU release rolls;
  `infrastructure/nvidia` offers the node's one card.
- Data: `infrastructure/storage` (local-path, class Retain), `infrastructure/postgres`, `infrastructure/redis`,
  `infrastructure/objectstore` (Garage, S3 for apps).
- Backup: `infrastructure/k8up` and `infrastructure/backup`, whose rest-server holds one repository per namespace.
- Observability: `infrastructure/prometheus` (with Alertmanager), `infrastructure/loki`, `infrastructure/alloy`,
  `infrastructure/grafana`, `infrastructure/gatus`.
- Admission: `infrastructure/admission` (form rule, the vendor list) and `infrastructure/app-attestations` (Kyverno).
- Apps: `apps/board`, `apps/hopin`, `apps/personas`, `apps/presentator`, `apps/skat`, `apps/songmaker`, `apps/speech`;
  board, hopin, presentator, skat and songmaker each have a `pull` layer that puts their release's images on the node first.
- Legal pages: `infrastructure/legal`; `infrastructure/design` is the one copy of the design kit.
- `infrastructure/namespaces`: the Namespaces that receive Secrets.

## 3. Runtime View

The core flow is a release reaching the cluster. Nothing changes the cluster but a merge to main.

```mermaid
sequenceDiagram
  participant App as App repository
  participant Bump as release-bump workflow
  participant Git as platform on GitHub
  participant CI as CI jobs
  participant Flux as Flux on the PC
  participant API as API server
  participant Node as k3s node
  Bump->>App: reads the newest release
  Bump->>Git: pull request that moves the app ref, as the release App
  Git->>CI: checks, cluster, quality gate
  CI-->>Git: green
  Git->>Flux: merge to main, fetched by the GitRepository
  Flux->>API: apply the pull layer
  API->>API: form rule, attestation check
  API->>Node: Job pulls every image of the release
  Flux->>API: apply the app layer, which waits for the pull layer
  API->>Node: Deployment rolls to the new ref
```

Flow: a new app release. Sources: `.github/workflows/release-bump.yml`, `.github/workflows/ci.yml`,
`infrastructure/pull/pull.yaml`, `clusters/pc/apps.yaml`.

## 4. Deployment View

One node. `scripts/bootstrap_pc.sh` installs the host parts, k3s and Flux; Flux then reads this repository's main
branch at `clusters/pc` and the private repository `platform-secrets`. The PC's own steps are the runbooks'.
GitHub Actions runs a copy: the `cluster-part` legs apply the layers a part declares to a k3d cluster, whose
`platform-secrets` source serves dummy Secrets, and whose cluster DNS answers every public name the tunnel's config
holds inside the cluster. Where a part runs Traefik and an app that names one, a job stand-in for the tunnel in
`cloudflared` ends TLS under a throwaway authority that those containers trust through `SSL_CERT_DIR`, and forwards to
Traefik's `web`. No leg reaches a public name.

## 5. Crosscutting Concepts

### Trust

Facts of today's boundaries, each held by a manifest or a cell:

- The only way in from outside is the tunnel. Cloudflare terminates TLS; Traefik's `web` admits only pods of
  `cloudflared` and `gatus` and trusts forwarded headers from the pod network. `mise run offline` suspends the
  Kustomization `tunnel` and ends `cloudflared`, which takes every public name off at once while the apps keep running,
  and `mise run online` brings them back (`docs/runbooks/take-the-platform-offline.md`). Gatus reaches `cloudflared`'s
  metrics port, the one NetworkPolicy opening it, to show the tunnel's state.
- On the PC Docker publishes a port that names no address on `127.0.0.1` only, on its default network and on every
  bridge network created under that default (`host/docker/daemon.json`), since ufw does not hold a published IPv4 port.
  It is a default and no boundary: an address written out is published there, and k3d writes `0.0.0.0` for its API port
  and for a registry it creates unless the command names an address. A container on the host's network opens its ports
  like any program, and ufw holds them.
- The tunnel's key exchange to Cloudflare is post-quantum only (`post-quantum` in `config.yaml`): on QUIC and on its
  HTTP/2 fallback alike it offers only post-quantum groups, so the tunnel goes down instead of falling back to a
  classical exchange.
- Namespaces enforce Pod Security `restricted`. `presentator` only warns, since its build worker's init container
  holds `NET_ADMIN` to load a packet filter that leaves the worker no connection but replies to its web.
  `nvidia` and `local-path-storage` carry no label, as both mount a hostPath.
- Postgres and Redis admit only their own namespace, and Garage admits only the web pods of presentator and songmaker,
  songmaker's music worker and scoring worker, board's pods and songmaker's backup pod, restore test and the loader of
  `db:load-dump`; songmaker's scoring worker holds the bucket's read-only key and its GPU worker none. Keycloak admits
  Traefik and its own namespace; backup repositories admit only a namespace's own user. The build worker's
  NetworkPolicy lets it send nothing.
- The NetworkPolicy `public-https` (`infrastructure/network/public-https`, a component board, skat, songmaker,
  personas and litellm include) lets a Pod that carries the label `hallucinai.de/public-https-egress` send to TCP 443
  outside the private, shared-address, loopback and link-local ranges, so no pod, node service or address of the PC's
  network is a target; it is the one definition of those ranges, and a Pod's other policies add to it.
- The NetworkPolicies of board and skat each let Traefik's pods reach their app, and Keycloak's pods too for the
  back-channel logout of its client, and each app's pod sends only to cluster DNS, its Postgres, its Redis and, through
  `public-https`, that port; board's also to `people-sharing` and Garage's S3 port. Board's Pod mounts no
  service-account token and no Secret but its own, its Postgres' password and its bucket's key.
- Nobody reaches the personas runner, whose agents act on text from outside. Its pods send only to cluster DNS, their
  Postgres, the LiteLLM front's port and, through `public-https`, the public internet on port 443.
- `people-sharing` reads the realm through a client of its own, which holds realm-management's `view-users` and no other
  admin role; that opens every account's profile, groups, roles, sessions with IP address, linked logins, consents and
  credential metadata, never a password. Its key is mounted in the poll container alone, its pod sends only to cluster
  DNS and Keycloak, and the ingress rule of its NetworkPolicy admits exactly the apps wired to read the list, board.
- songmaker's daily evidence anchor, the CronJob `anchor-evidence` of the music worker's image, takes `public-https` to
  reach the OpenTimestamps calendars: its own NetworkPolicy lets it send only to cluster DNS and its Postgres, and
  nothing reaches it. Its code asks only the hosts on the opentimestamps library's whitelist, with a timeout and a size
  bound per answer, since a policy cannot name a host. songmaker's web and music worker carry no egress policy, so the
  anchor is not the only pod of the namespace that reaches outside it; of the pods that have one, only the anchor opens
  TCP 443.
- The API server admits an image only as a vendor repository at a sha256 digest or a full app ref
  (`infrastructure/admission/image-vendors.yaml`). Kyverno's `app-attestations` admits an app ref only with the
  attestation quality's release workflow signed for that repository's main branch. A Pod's create and image change
  meet both; workload objects meet the form rule.
- The bootstrap declares one apt source beside Ubuntu's archive: NVIDIA's container toolkit, whose key `mise.toml` pins
  by fingerprint and apt trusts for that repository only.
- Secrets live in `platform-secrets`, decrypted by Flux with the age key in the Secret `sops-age`; this tree holds
  none, and the tunnel's token and credential are one Secret.
- The ServiceAccount `bridge` of `speech-bridge` reads the two speech Deployments and scales only the CPU
  one; no right reaches the GPU Deployment's scale, so no Job can start or stop the card's user.
- The release App's private key lives only in the environment `release-bump` of platform, which only a job on main
  reads (`docs/github-settings.md`, GH-8). The App is installed on platform alone with `contents` and `pull_requests`
  write, and main refuses its updates.
- `mise run keys:check` sends a key only to its own issuer: each verify kind that sends one fixes one API host in the script, no table row
  names a host, and the value reaches curl on its standard input alone (`docs/operations.md`, OPS-27 to OPS-39 and OPS-56 to OPS-60).
- The PC's daily `github:check` holds no credential of its own: it plans with the operator's gh login, which may change
  every setting, and never passes `--apply` (`docs/github-settings.md`, GH-10).
- LiteLLM's provider keys reach no host but those `infrastructure/litellm/egress-allowed.yml` lists: only `agent-egress`
  dials out, through `public-https`, and it dials only those upstreams. LiteLLM's own pod does not take that rule.
- Keycloak's admin console, LiteLLM's admin page, Grafana and Gatus are reached through a port-forward from the PC; the
  tunnel routes none of them. Only the realm `hallucinai`, its localization and its static resources are routed.
- No access token carries a person's name or e-mail address; the ID token and userinfo do.
- An app's ordinary access token for a person carries no right at the person's account, as long as the app does not ask
  for the scope `account-theme` at sign-in. An app gets the right by exchanging its own token for that scope; it reaches
  the whole account and lasts no longer than the ordinary token. An app that is taken over can make the exchange, and
  hopin's client can also exchange the token of a person's own agent, which names hopin.
- A declared test person can sign in to hopin, skat, board, presentator and songmaker only during a run of `mise run live:check`: at rest it is disabled with no
  credential, and the boundary that keeps its password from a non-cooperative agent is the operator's account on the PC;
  an app's live journeys get only that app's session cookies of the run, in a file deleted on exit and valid until the run
  signs out; the boundary that keeps a copy from a non-cooperative journey is the operator's account, as for the password.
- Each app connects to its Postgres as its own role, named like its namespace: the owner of its database and of every
  object in it, no superuser and a member of no role (`infrastructure/postgres/scripts/app_role.sh`, at every start), so
  a flaw in an app reaches its own data and not the server: no program, server file or untrusted extension. The
  server's superuser `postgres` has no password, so only `kubectl exec` through the container's local trust reaches it,
  for the platform's tools that name it. A boundary, Postgres' privileges, whose cases
  `tests/postgres/an_app_role_is_refused_programs_server_files_and_untrusted_extensions.sh` and
  `tests/postgres/every_app_role_owns_its_database_and_is_no_superuser.sh` list.
- Each Postgres declares the role `reader` at every start (`infrastructure/postgres/scripts/reader_role.sh`), with no
  password and no right but `pg_read_all_data`'s, and `mise run db:read <namespace>` runs an agent's SQL as it through
  `kubectl exec`, in a read-only session whose timeouts it sets, after a check that the session is that role. It is a
  tripwire, an aid for a cooperative agent that stops a mistaken write: its contract is the refusals
  `tests/postgres/reader_refuses_the_listed_writes_and_returns_at_start.sh` lists, and the boundary against a
  non-cooperative agent is the operator's account on the PC, whose cluster-admin kubeconfig reaches the superuser
  through `kubectl exec`.
- `mise run logs:count` is an agent's one way to read live log events: it sends one fixed GET to Loki's instant query
  endpoint through the API server's Service proxy, builds only aggregating queries and prints only numbers and code
  values from a `vector` result, so no line leaves Loki; that it sends only the one GET and prints only from a `vector`
  result holds in the script and its review, not in a cell case. It is a tripwire, an aid for a cooperative agent: its
  contract is the cases of `tests/loki/logs_count_prints_only_counts_and_codes_of_named_events.sh`, and the boundary against a
  non-cooperative agent is the operator's account on the PC, whose kubeconfig reads every line. The access that can
  only read is that endpoint, through which no LogQL query writes; an RBAC role adds nothing, since one with only `get`
  on `services/proxy` cannot limit the proxied path, so it would add a credential and stop nothing more.
- Flux reads two sources: this repository's default branch and `platform-secrets`.

### Proof strategy

CI is the gate (`.github/workflows/ci.yml`). `checks` runs the tree's own tests and the scripts' unit cells; `scope`
chooses the parts of the cluster matrix from the changed paths (`tests/flux/parts.yaml`): a pull request or a push runs
the part `core`, which reconciles the whole tree, and the parts its changed paths touch, and every part but the
nightly-only one for a path no part claims. The nightly run on main and a run dispatched on demand execute every part,
the nightly-only `ai-gateway-outage` among them, and `report-failed-full-run` comments a red one's link on the platform
head's standing item. The `cluster-part` legs apply each part's layers to k3d and run its cells: each part lists
them, with their arguments, env and phase, in `tests/flux/parts.yaml`, the one owner, and three generic steps of the job
run them through `tests/flux/run_part_cells.sh`, so that a run page shows one step per phase with a header line per cell
and a summary table; `ci.yml` holds a `matrix.part ==` condition only on a setup step. The leg of `core` runs the
cluster's admission policies, the one owner of which image may run, over every Pod spec the tree names and every
image reference in the env of ci.yml and of the cells in `tests/flux/parts.yaml`, and adds the release checks the
policies cannot make: each app ref's tag, attestation and signer commit. `cluster` is the one job the gate reads under
that name, red unless every leg the scope started succeeded; `bootstrap` runs the host step on a bare Ubuntu image;
`opentofu` tests both roots; `keycloak-hold` and `app-garage` prove the two entries an app's own CI calls, and on a
pull request that brings a newer Keycloak `keycloak-hold` also carries the old release's database forward on a restored
copy and back; `litellm-bump` carries the database of a pull request that moves LiteLLM to a newer release forward on a
restored copy and back; `release-bump-scope` judges every `release/*` pull request of this repository and every pull
request the release App authors with the base's `scripts/release_bump_scope.sh`, run on the merge commit read as data,
so that a bump changes only one app's release Component, legal copies and their entries, and passes every other run;
`quality` is the shared gate. A cell is a script under `tests/<area>/` named for what it proves.
`fresh-machine.yml`, dispatched on demand and never by a pull request, boots a fresh Ubuntu VM in LXD on a hosted runner
and plays the operator's moves from the runner (`tests/fresh-machine/`): a clone, two runs of `scripts/bootstrap_pc.sh`
in logins of the guest, the throwaway age key and the candidate overlay in place of the deploy key. The runner's cells
then reach the guest's API server through a tunnel over `lxc exec` and judge every layer Ready; the candidate server and
the stand-in values of `tests/flux/stand_in.vars` are the `cluster-part` job's own. The job also starts a container of
the pinned Postgres image in the guest's Docker and fails when its first process, a child of it or a process of
`docker exec` carries a stacked AppArmor label, which is why Docker's profile needs no host copy.
`release-bump.yml` computes each app's bump on its schedule or on dispatch, without a write credential, and on main its
job `publish` opens or updates the bump's pull request as the release App.

### Persistence and backup

A namespace with a database includes `infrastructure/postgres`: its own Postgres on the Retain class, its claim
carrying the prune annotation. k8up backs each up weekly into the namespace's repository on the rest-server, with a
monthly check; `backup:now` takes one backup and proves it with the restore test. songmaker's ACE-Step checkpoints are
in no backup and come back through its download script (`docs/runbooks/install-the-pc.md`).

## 6. Constraints and reasons

- Charts reach Git rendered (`charts:render`, never edited by hand); `cluster` fails on a difference, so what Flux
  applies is what CI judged. Helm runs only there. A chart or image bump changes version, digest and the pinned
  images together; Renovate sees an image only where `values.yaml` states repository, tag and digest in that order.
- Apply order: `namespaces`, `platform-secrets`, `tunnel`; `admission` after `namespaces`, every workload layer after
  `admission`, a layer with an app ref after `app-attestations`. `storage`, `k8up` and `objectstore` come before the
  layers that use them. Nothing waits for `nvidia`.
- The root Kustomization health-checks only its controllers and source, so a failing layer reports itself and the
  root keeps applying the rest.
- A Namespace with Secrets carries `prune: disabled`: neither a prune nor a revert may delete it with its Secrets. One
  removed from Git leaves only after its Secrets left `platform-secrets`. Prometheus' Namespace stands there too.
  A Namespace moves between Kustomizations in one commit when the layer that drops it depends on
  `infrastructure/namespaces`, directly or through its `dependsOn` chain: `namespaces` applies first and sets the prune
  annotation and its own owner labels on the live object, so the dropping layer's garbage collection skips it.
- k8up skips Snapshot objects, which would record the repository URL with its password, and backs up only a claim with
  its annotation. A namespace that joins the backup joins its component, its `rest-users` entry and the rest-server's
  NetworkPolicy, and the rest-server needs `kubectl -n backup rollout restart deployment/rest-server`, since it builds
  its users at its start.
- The kubelet caps its crash-loop back-off at 30 s for every container on the node (`host/k3s/kubelet.yaml`, loaded by
  `kubelet-arg: config=` in `host/k3s/config.yaml`), where the default doubles from 10 s to 300 s. After a reboot Keycloak
  answers later than the apps start, and an app that reads its discovery at start exits until it answers, so the cap is
  what bounds the app's outage: it serves at most 1.5 times the cap (the pod worker's jitter) after Keycloak answers,
  plus its own start, after an outage of any length. A wrong issuer stays in CrashLoopBackOff with the app's own refusal
  at every restart. The cost is that every broken container restarts every 30 to 45 s, so more log lines and about 80
  to 120 restarts an hour per looping pod; `PodRestarting` fires with or without it. k3s copies the file into its own
  drop-in directory and keeps the copy after the line goes, so `bootstrap:k3s` deletes the copy before every k3s start
  it causes, and restarts k3s while a copy exists and the config loads no kubelet file. The removal is `docs/runbooks/remove-a-host-part.md`; `tests/k3s/a_crash_looping_container_restarts_within_the_kubelet_cap.sh`
  proves the cap on k3d.
- Postgres passwords use `A-Z a-z 0-9 - _`, as LiteLLM reads one unescaped in a URL.
- cloudflared reads its lines once at start, so the Deployment carries the annotation checksum/config.
- Alloy is a plain manifest, since the chart's ClusterRole grants `secrets`, `configmaps` and `nodes`. It drops a line
  older than one hour, since Loki deletes a chunk by its newest line.
- `src/legal` has its own `pyproject.toml` and no root one, which would make `tests/` a judged tree.
- A k8up bump replaces the sha256 of its chart and CRD lines in `mise.toml` by hand.

## 7. Not chosen

- A Helm controller: its output would differ from what CI judges. Reopens only with a way to render it in CI.
- Alloy from its chart: no value narrows the ClusterRole. Reopens when one does.
- Time-slicing the card: one unit, one holder, chosen by `gpu:use`. Reopens when two GPU users must run together.
- Redis that persists: what must last lives in the app's Postgres. Reopens when an app needs a queue that survives.
- An init container per app that waits for Keycloak's discovery: it needs a bound, and an outage past the bound puts it
  into the same growing back-off; a wrong issuer fails only after the bound, with curl's text; and each app names its
  issuer setting differently. The node's crash-loop cap bounds every app's wait at once. Reopens when an app must not
  restart at all while Keycloak is down.

## 8. Risks and Technical Debt

- k3d proves neither the tunnel's edge, the token mount, `/ready`, the card nor the runtime handler
  (`docs/runbooks/gpu-runtime-handler-missing.md`), and no mail delivery; only the PC's synthetic alert does. A Pod
  that names the `nvidia` class without the limit might reach the card.
- k3d reads a stand-in for `platform-secrets`, so CI never sees an image ref the real `platform-secrets` or a
  `substituteFrom` Secret holds; on the PC the admission layer judges its form and attestation, never its tag or signer
  commit.
- Scaling Kyverno to 0 opens the attestation check, since Kyverno deletes its webhooks then; only cluster-admin or
  Flux can. While ghcr.io or Sigstore's mirror is unreachable, a new or image-changed app Pod is refused until
  `admission:pause`; a forgotten pause raises no alert.
- Alertmanager's failed sends show only in its counters; a rotated password is read after the next restart.
- A volume outlives its claim, but k3s's uninstall script deletes the volume objects: restic is the only restore path of
  what it backs up, and its repository is a claim on the same disk.
- OpenTofu provider 6.13.0 cannot carry `require_extra_approval_for_unattributed_changes` and returns no default for a
  `true_false` property; a test holds the count at 0.
- `fresh-machine.yml` proves no card (the GPU driver and runtime handler, named above), no
  public route, no real Secret and no data, and its guest is a server image, not the PC's desktop install. The layers
  apply from GitHub's main until the second run prints the deploy key and the overlay switches the root to the candidate,
  and a start between 00:00 and 01:30 UTC is refused, since the guest's nightly live check runs at 01:30. It records
  `Linger`, which no bootstrap part sets.
- Renovate misses the digests in `ci.yml`'s `env` and the LXD snap track in `fresh-machine.yml`, and opens no pull
  request of its own.
