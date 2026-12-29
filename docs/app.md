# An app on the platform

Reference for the head who moves an app onto the platform or changes how it runs there. It says what an app may rely on,
what every app offers, what its move proves, and where each rule is checked. It restates no mechanics of its owners:
`docs/ARCHITECTURE.md` (the platform's parts) and quality's release path and gate.

## Scope and trigger

This section holds ruled sentences.

- The standard covers every app that runs on the platform or moves onto it. The rules on state bind only an app that
  keeps state. Libraries are not covered; they release through quality's path alone.
- An app meets the standard with its move onto the platform; an app already there meets it in its next platform change.
  A deploy path that is leaving is never changed to conform.
- Platform owns the rule. Each rule a machine can check is checked where the checked file lives: platform's CI and
  admission for the manifests under `apps/`, quality's gate for what lives in an app repository. A check of an app
  repository cites this document.

## Several pods

This section holds ruled sentences. These rules bind every app and service on the platform, so that several pods of it
can serve at once and any pod can be replaced at any moment. Their trigger is their own: new code follows them at once,
so no change adds state that lives only in a pod, and a gap in what exists closes in that app's own items.

1. The truth lives in the owner's own Postgres; process memory holds only caches that can be rebuilt.
2. Short-lived shared state (rate windows, signals, leases, live room state) lives in the owner's own Redis; an app or
   service without such state runs no store.
3. A signal carries no data: it wakes, and the receiver reads the store, again at every reconnect.
4. Sessions go through webauth's optional Postgres extra (session store, sign-in transaction shell, expired-session
   sweep, table definitions the app's migrations apply) over the app's own database connection, session ids hashed at
   rest. Each app keeps its accounts table, `SubjectUserStore` and `AuditSink`; its own session adapter is a predecessor
   that leaves. Rate limits are shared (webauth's `RedisRateLimitBackend`), never per pod.
5. Nothing correct depends on a process lock or clock: a row lock, advisory lock, Redis `SET NX` or unique key
   serialises, and a timer is a stored deadline.
6. Recovery takes back only work whose owner is gone (owner id plus heartbeat), never all active work at a start.
7. A live connection (WebSocket, SSE, WebRTC) may sit on one pod; on SIGTERM the pod drains it, and a reconnect to any
   pod resumes from the store.
8. Pods share nothing through a disk: a file that more than one pod needs lives in the platform's object store (S3
   API), pods talk only over the network (no unix socket or file on a shared claim), and a claim belongs to exactly one
   pod (its Postgres's, or a cache of its own). The GPU workload stays bound to the machine that holds the card.
9. Every shared format works side by side: an old version keeps serving a schema that only expanded, and queued jobs,
   signals and cache keys stay readable across one release. Migrations are expand-then-contract.
10. Each app declares its connection budget below its Postgres' limit, counted as Connections below says.
11. Readiness means "can serve", so a surge pod turns Ready: in personas a pod is Ready while it contends for agents,
    before it holds one.

Each app proves these rules in its own CI with two app processes against one Postgres and Redis. Platform's two-pod
cells in the `cluster` job prove only the manifest: two pods Ready, a rollout without an unavailable moment and, where
Where each rule is checked says so, no failed request of a client that holds the route cookie.

Keycloak and LiteLLM are the exception: each keeps one pod with `Recreate`, so a change of one interrupts it.
platform#1634 ends the exception.

## What an app may rely on

An app uses only the capabilities it needs; nothing obliges it to consume one.

- A host on Traefik's `web`, reached only through the platform's tunnel. A tunnel line changes in a pull request. The Service an Ingress routes
  to carries Traefik's sticky-cookie annotations, the same on every app's, so that the app can run several pods
  without a change of its own: a visitor's requests then reach one pod, by a host-only cookie that lives for the session.
  The exception is the agents runner's member client, which keeps no cookie, so its `/mcp` requests reach any pod.
- **A stop that Traefik sees first.** A `RollingUpdate` Deployment behind an Ingress includes the Component
  `infrastructure/network/unrouted-before-stop` and carries its label. When its pod is deleted, the pod turns unready
  within about two seconds, and the app gets SIGTERM only after a pause longer than Traefik needs to let go of the pod,
  so a rollout sends no request, with or without the cookie, to a pod that no longer answers. The app serves as usual
  until SIGTERM. Its grace period covers the pause and its own drain. A pod that dies without being deleted has no such
  pause. A `Recreate` Deployment has no pause, which would only lengthen its outage.
- Its own Namespace with Pod Security `restricted` enforced, never pruned (presentator's enforces none, since its build
  worker's init container holds `NET_ADMIN`: `apps/presentator/worker.yaml`, #589), and a NetworkPolicy naming its
  senders. The Namespace is an entry in the platform's namespaces layer (`infrastructure/namespaces/namespaces.yaml`,
  prune disabled), added in a pull request.
- In the `cluster` job our public names answer inside the cluster, and an app's HTTPS client must load OpenSSL's default
  verify paths, as webauth's does: the job's containers that name one trust its throwaway authority through
  `SSL_CERT_DIR`. An app that reads the realm's discovery at start belongs in a part that applies `keycloak` and
  `traefik` (`tests/flux/parts.yaml`).
- A start that fails while a dependency is down restarts within the node's crash-loop cap, not the kubelet's default of
  300 s: the kubelet caps every container's back-off at 30 s (`host/k3s/kubelet.yaml`), and restarts come 30 to 45 s
  apart. An app that reads the realm's discovery at start and exits 1 while the issuer is unreachable serves at most 45 s
  after Keycloak answers, plus its own start. A start that waits in an init container for a dependency is not chosen
  (`docs/ARCHITECTURE.md`, Not chosen); the app's refusal names its setting, which the log shows at every restart.
- Secrets from `platform-secrets` (SOPS with age), mounted as files. An app with no Secret of its own has none.
- Its own Postgres in its Namespace, from the base `infrastructure/postgres` that `apps/<app>/kustomization.yaml`
  includes, so the app's one Kustomization owns it and `db:load-dump` can suspend it with the app.
- Its own Redis in its Namespace, from the base `infrastructure/redis`, at `redis://redis:6379/0`. It keeps nothing: a
  restart empties it.
- Its private image, pulled through the Secret `ghcr-pull`. The ref moves in a pull request.
- A pull layer, where the app has one (`apps/<app>/pull`, the Kustomization `<app>-pull`, on the base
  `infrastructure/pull`): its Job pulls every image of the release onto the node as an image volume before the app's
  layer, which waits for it, rolls them, so a `Recreate` stops the old pod only for the new one's start. The Component
  `apps/<app>/release` owns the ref, and the app and its pull layer include it. A failed or slow pull leaves the pull
  layer not Ready: the old release serves, and the app's other manifest changes wait with it. The finished Job's pod
  stays until the next release replaces the Job, so the node keeps the image. A pull layer is a predecessor of the
  rules on several pods: a rollout with `maxUnavailable: 0` pulls while the old pods serve and needs none.
- Provenance: the `core` leg of platform's `cluster` job checks a bumped ref's tag, attestation and signer. On the PC,
  the admission policy `app-and-vendor-images` checks the ref's form and Kyverno's policy `app-attestations` (`infrastructure/app-attestations`)
  verifies the SLSA provenance attestation of every app ref of a Pod on its create and on a change of its images, for the
  apps whose repository it names, with Kyverno's own pull credential, so a Pod without `imagePullSecrets` is judged too.
  A new app's repository joins its attestors in the same pull request as its layer; an app ref of a repository without an
  attestor is refused. Kyverno is a single replica: while it is down with its Deployment at one replica (a crash, a
  restart, a drain, a lost node) its webhook configurations stay and every Pod create or image change of an app is
  refused. A Deployment scaled to 0 or deleted while Kyverno runs is its own shutdown, in which it deletes its
  webhook configurations, so the check is then open. The head's `mise run admission:pause` ends there on purpose, and
  `mise run admission:resume` restores the check.
- An S3-compatible object store, for the files of rule 8: the Service `s3` in Namespace `objectstore`,
  Garage behind it, one bucket and one key per app (`infrastructure/objectstore`). The bucket is named like the app's
  Namespace and holds read and write rights for its key alone; the key neither owns the bucket nor makes another. Where
  the Namespace's Secret `object-store-backup` holds a key, the bucket holds read rights for that key too, and for it
  alone beside the app's: it is the bucket's read-only key, for the backup and for a process of the app that only reads,
  and can write nothing. An app
  gets a bucket in a pull request that adds its Namespace to `infrastructure/objectstore/namespaces.txt`, and the Secret
  `object-store` in `platform-secrets`, which the Job `apply` reads through its ClusterRole. The contract, in the
  environment of each Deployment that uses the bucket:
  - `AWS_ENDPOINT_URL_S3`, the Service's address, and `AWS_DEFAULT_REGION`, the store's region, which the SDK reads by
    these names;
  - `AWS_SHARED_CREDENTIALS_FILE`, a file of the Secret `object-store`, or of `object-store-backup` where the process
    only reads, key `credentials`, in the INI form the SDKs read (`[default]`, `aws_access_key_id`,
    `aws_secret_access_key`);
  - `<APP>_S3_BUCKET`, the bucket's name.

  A Python app's adapter uses boto3 from 1.36 on, made with no endpoint, region or key argument, since botocore reads the
  three variables above, and with `Config(s3={"addressing_style": "path"})`, as cluster DNS resolves no bucket subdomain.
  It makes one client per process, so a rotated key takes effect at the restart that reads it, and an async app calls it
  through anyio's threadpool. aiobotocore lags botocore's releases and pulls aiohttp, obstore does not read the shared
  credentials file, and minio-py reads no endpoint from the environment. An app's CI drives its adapter against the real
  Garage through the action `.github/actions/garage`, never an imitation of AWS: it starts Garage at the image and with the
  `garage.toml` that `infrastructure/objectstore` holds at the commit it is pinned at, makes the bucket named by its input
  `bucket` (default the repository's name), imports a key it generates, and exports the three variables above, with the
  bucket as its output `bucket`. An app pins it as `uses: overnightworks/platform/.github/actions/garage@<commit sha>`.
  The store has no object
  versioning and no `If-None-Match` on a write. Plain HTTP stays inside the cluster. A bucket is backed up only where
  its app's layer declares it (below). A weekly Backup stages what a declared bucket gained since the last one up to about
  33 GB, the bound under which an app may keep a file that is its only copy in the bucket; its window is `PRE_SYNC_BUDGET`
  in `infrastructure/postgres/backup/files/files.yaml`. The figure assumes objects of about 35 MB (songmaker's audio) on the
  PC's NVMe at the 115 MB/s that a probe measured (Garage with its fsyncs into the staging disk, the slowest of three runs of
  150 objects, the data just written); smaller objects stage less, since each costs about 0.15 ms of listing.
  `mise run backup:now <namespace>` stages a larger first copy or week without the Backup's deadline, in its own Pod, before
  its Backup. A Backup or a seed refuses a copy that would leave less free than the kubelet's eviction threshold plus any
  storage reservation, naming counts and bytes. The restore command puts back each object's key and bytes,
  not its Content-Type (guessed from the extension), its user metadata or its server time, which becomes the time of the load.
- The list of who says yes to agents, whose address, format and times `docs/people-sharing.md` states. An app that reads
  it adds three things:
  - `<APP>_SHARING_LIST_URL`, the list's address, in the environment of the Deployment that serves the app;
  - an egress rule to the pods of `people-sharing` on their port, in the app's own NetworkPolicy;
  - a place for its pods in the ingress rule of the NetworkPolicy `people-sharing`
    (`infrastructure/people-sharing`).
- **Its names in the realm.** Keycloak's realm `hallucinai` (`infrastructure/keycloak/realm.yaml`) holds an app `<name>`'s objects under one scheme: the client `<name>`, through which it signs people in; the group `/apps/<name>` and, where the app has admins, `/apps/<name>/admin`, which mean what webauth's host contract (APP-03, APP-04) says; the group `/apps/<name>/mcp`, whose members' agents may reach its MCP endpoint; and the client scope `mcp-<name>`, which a token for that endpoint carries. Two names belong to the fleet: the group `/agents`, which holds every agent with an account of its own, and the public client `agents`, through which a person's own agent signs in. The app's Deployment hands each name the app uses to the container that checks tokens, as a plain environment value under the same key in every app: `REALM_CLIENT_ID`, `REALM_LOGIN_GROUP`, `REALM_ADMIN_GROUP`, `REALM_MCP_GROUP`, `REALM_MCP_SCOPE`, `REALM_AGENT_GROUP` and `REALM_MCP_CLIENT_ID`. Two names of services belong to the fleet too: the group `/services/litellm`, the AI gateway's right, under `REALM_AI_GROUP`, and the client scope `speech-service-audience`, the speech service's, under `REALM_SPEECH_SCOPE`; the Deployment hands them whether or not the app's code reads them yet. An app's client has full scope off, lists the fleet's client scope `account-theme` as optional and has the token exchange on, and no `REALM_` key hands that scope, because webauth owns its use. A service's own names (speech's client, role and group) stand in its own configuration. The app maps the keys onto its own settings and holds no literal of them. A container that hands any `REALM_` key hands every one that the realm file demands of its app, and the check judges the two service keys when handed and never demands them. No container under `apps/` takes `envFrom`. Which clients may ask for an app's scope, and which agents are members of its MCP group, is the app's choice, written in the realm file.

Provided for an app's database: the app's role, named like its namespace, which owns the database and may create tables, views, sequences, types, plpgsql functions, triggers, temporary tables and trusted extensions in it and is no superuser, so an untrusted extension, a server file or a program is not provided; the role `reader`, which the base declares and a delegated agent reads the store through (`mise run db:read <namespace>`), so the app grants it nothing, and whose connections count against `max_connections`; a weekly k8up backup into its own repository on the platform, kept 4 weekly and 3 monthly, with a monthly `restic check` and a monthly restore test (`infrastructure/postgres/backup`, which keycloak, litellm, hopin, skat, board, songmaker, personas and presentator include). Where an app's layer also includes `infrastructure/postgres/backup/files` and names a claim, the backup copies that claim beside the dump. Where it also includes `infrastructure/postgres/backup/files/bucket`, the backup copies the Namespace's bucket beside them, read with its read-only backup key, in the same snapshot, and the monthly restore test reads one unchanged object of the latest snapshot and compares its sha256 with the live object's, read with the same key. `mise run db:load-dump` restores the database, the claim and the bucket of one snapshot together and refuses a bucket that holds objects unless `--empty-bucket` (restore-a-database.md). Not provided: a backup of a claim that no layer names, a database's backup without its layer including that component, a backup of a bucket that no layer declares, a copy of anything off the PC, and large objects, since `mise run db:load-dump`'s one transaction does not hold with them. A dead disk loses every app's data.

## What every app offers

- **Release.** Its images come from quality's release path; their number, names and tags are that path's and the app's.
- **Description.** Its manifests live only in platform, under `apps/<app>/`. Its image ref changes only in a pull
  request; a value the image validates, such as a caller table, changes in the same pull
  request as the ref. For an app with a Component `apps/<app>/release`, platform's `release-bump` workflow opens that
  pull request from the app's newest release, as the release App, and updates it with each later one;
  `mise run release:bump <app> [version]` makes the same pull request by hand. A bump sets the tag and digest, refreshes
  the legal copies of an app that has legal pages and rebuilds the legal pages, and pushes `release/<app>` only when its
  patch differs from the open branch's or the branch conflicts with main. That branch belongs to the bump, which
  overwrites any other commit on it, so another change goes into an ordinary lane. A release that must not land is held
  by closing its pull request without deleting the branch: no run opens that version again, reopening the pull request
  lifts the hold and the next release opens a new one. A release whose merged bump was reverted is proposed again by the
  next run; close that pull request to hold it. A red run is repeated by a new dispatch (`mise run release:fetch`), never
  by a rerun, which would publish the old run's output. A release that needs other settings (a changed legal page set, a
  new variable) stays an ordinary lane. A bump covers a Component whose images come from one repository of the
  owner, named by `newName` or `name`, and moves each image to the new version with the variant suffix its tag
  carries (speech's two images of one repository, the second tagged `<version>-gpu`); a Component of images
  from two repositories stays an ordinary lane.
- **Pod shape.** Each pod passes Pod Security `restricted` in its namespace and admission's image policy; presentator's
  build worker passes `baseline`, and only its init container's `NET_ADMIN` exceeds it (#589).
- **Readiness.** Each long-running process exposes a readiness check, an HTTP route or a command, that fails while it
  cannot serve. Flux reports a layer Ready only once its pods are, so a check that passes too early hides a broken start.
- **Liveness.** A liveness probe, where a process has one, asks a path that checks only the process itself, never a
  dependency: the kubelet restarts a container whose probe fails, so a probe that waits on the database restarts the pods
  over and over in its outage, and their backoff delays the recovery. What the app cannot serve without stays in the
  readiness check.
- **Connections.** A Deployment or CronJob that opens its Postgres declares the connections one pod may hold: the pool
  and overflow variables its container sets (`DATABASE_POOL_SIZE` and `DATABASE_MAX_OVERFLOW`, counting one more for
  init-time engines), or, where the app or its vendor fixes them, the annotation
  `hallucinai.de/postgres-connections-per-pod`. The sum over the namespace's Deployments and CronJobs of their pods x
  that figure, plus the backup's dump and the connections of the role `reader`, must stay within the base's
  `max_connections` less its reserved slots. A `Recreate` Deployment has its replicas. A `RollingUpdate` has
  2 x replicas + surge pods, since a pod being stopped is no part of the surge and may hold its connections while the
  surge pods start, and each surge pod adds 1 connection where its init container migrates the database. A CronJob
  counts as its Job's `parallelism` (one unless set) of pods at once and must set `concurrencyPolicy: Forbid`, so that
  no run overlaps another; a Job that retries (`backoffLimit` above 0) sets `podReplacementPolicy: Failed`, so that a
  retry starts only once the failed pod has ended.
- **Configuration.** Live settings come from the manifest's environment, secrets from files `platform-secrets`
  supplies; no live secret is a plain environment value, since an environment value passes to every child process. How
  the app finds its files (`*_FILE`, a secrets directory) is the app's.
- **People routes.** An app that keeps data about people answers the export and erase routes of `docs/people.md`:
  it mounts them once the platform hands it `REALM_PEOPLE_CLIENT_ID` (the people client's name) and keeps them off
  until then.
- **No second deploy path.** For the live app, its repository keeps no compose file, deploy script, systemd unit,
  backup script or monitoring stack; each leaves through an item on the app's board.

## Where each rule is checked

| Rule | Checked by |
|---|---|
| Image ref is a full app ref at a release, verified by tag, attestation and signer; the image comes from quality's path | the `core` leg of platform's `cluster` job (tag, attestation, signer commit on quality's main); [quality's release path](https://github.com/overnightworks/quality/blob/main/docs/release.md) in the app's own release |
| Image form (listed vendor at a digest, or a full app ref) on every Pod create or change | admission policy `app-and-vendor-images` |
| An app ref carries a provenance attestation signed by quality's release workflow for its own repository, on every Pod create or image change | Kyverno's policy `app-attestations`; platform's `cluster` job proves a refusal by server-side dry-run and every live app ref admitted |
| Namespace enforces `restricted` (presentator's warns and audits only); Deployment is `Recreate` or a `RollingUpdate` that never takes a pod away before its replacement is Ready, Available with all its replicas Ready, every container at the Deployment's digest | platform's `cluster` job, for each Deployment under `apps/` |
| A Deployment's pods, with those still stopping in a rolling update, its surge, a CronJob's pods (its concurrencyPolicy is `Forbid`), the backup and the role reader, stay within its Postgres' `max_connections` | the `checks` job, by rendering the layers of hopin, songmaker, personas, skat, board, presentator, Keycloak and LiteLLM |
| A name a manifest under `apps/` hands under a `REALM_` key is a plain value, declared in `realm.yaml` as an object of that key's kind, and the layer's own app's or one of the fleet's; every key the realm file demands of the app is handed; no container there takes `envFrom` | the `checks` job, by rendering every layer under `apps/` that `clusters/pc/apps.yaml` names |
| Every Service an Ingress routes to carries the same five sticky-cookie annotations | the `checks` job, by rendering every layer of `clusters/pc` |
| A second request with the cookie reaches the same one of two pods, and the cookie is `Secure`, `HttpOnly` and host-only | the `cluster` job's part `ingress`, on a throwaway namespace |
| No request of a client that holds the route cookie fails in a rollout | the `cluster` job's part `load-2`, on a stand-in and on skat, and its part `presentator`, on presentator's web |
| Every `RollingUpdate` Deployment behind an Ingress has the container `routed`, a preStop pause and a grace period above it, and no `Recreate` one has either | the `checks` job, by rendering every layer of `clusters/pc` |
| A Pod with board's labels reaches its Postgres, its Redis and public port 443 and neither the node, the API server nor an address of the private, shared-address, loopback or link-local ranges | the `cluster` job's part `board` |
| A Pod with board's labels, settings and key puts and gets an object in board's bucket under board's NetworkPolicy, and the key reaches no other bucket | the `cluster` job's part `board-2` |
| songmaker's music worker writes, lists and deletes in its bucket, its scoring worker only reads it, and its GPU worker gets no connection to the store | the `cluster` job's part `apps` |
| A Pod with skat's labels reaches its Postgres, its Redis and public port 443 and neither the node, the API server nor an address of the private, shared-address, loopback or link-local ranges | the `cluster` job's part `load-2` |
| A Pod with personas' labels reaches its Postgres, public port 443 and the tunnel's public names and neither the node, the API server nor an address of the private, shared-address, loopback or link-local ranges | the `cluster` job's part `backup-1` |
| board's Pod holds no service-account token and no Secret but its Postgres' password, its own sign-in secrets and its bucket's key | the `cluster` job's part `board` |
| An app that reads discovery at start turns Ready on the realm inside the cluster, and not without it | the `cluster` job's part `board` |
| board's pod, in an outage of its Postgres, turns unready and is not restarted, and turns Ready again once it is back | the `cluster` job's part `board` |
| A container that exits while its dependency is down restarts within the kubelet's cap and turns Ready within it once the dependency answers | the `cluster` job's part `ingress` |
| Two pods are Ready and a rollout restart keeps both available | the `cluster` job, for personas, skat and presentator's web |
| Manifests live under `apps/<app>/` and reconcile | the `cluster` job through the app's own Kustomization, named like its directory, which the `checks` job requires for every directory, and for a pull layer `<app>-pull` |
| Every app ref an app renders is an image volume of its pull layer's Job, and a container mounts every volume | the `checks` job, by rendering both |
| The pull layer's Job completes before the app's ReplicaSet is created, and the app's pods find the image on the node | the `cluster` job |
| Env files pass quality's rule | quality's gate rule `env-file`, in the app repository |
| A readiness check exists; secrets are files; no second deploy path | not machine-checked; the move checklist's answers carry them |

## The move checklist

Each app's move item answers every line with evidence before the app takes live traffic on the platform. Platform's head
checks the answers as owner; a line not yet held names its owning item and stays open on the move.

1. **Capabilities.** Which capabilities above the app uses, and which it needs that the platform does not provide yet.
2. **Open prerequisites.** Each with its owner item.
3. **Runtime and configuration interface.** Its processes and the Deployment each runs in, its images, ports, readiness
   checks, settings, secret files, writable paths and resource needs.
   The Deployment names the app's listen address through its own host setting (set to `0.0.0.0`), so the app's
   default can stay loopback.
4. **State recovery** (an app that keeps state). Each piece of state named as truth or cache; where its truth lives
   (its Postgres or its bucket; a claim or its queue only while the app does not yet meet rules 1 and 8) and why,
   against the alternatives; how database and files are backed up and restored into one consistent state; a restore
   driven once and verified at the application level (the app serves the restored data), not by row counts alone. What
   a lost queue or lock costs goes to the operator when it is a data loss.
5. **Rollout and migration safety.** Who runs migrations and when; whether old and new versions run side by side
   (rule 9) or, while that gap is open, writers stop first; what a failed migration leaves; how a rollback works once the
   schema has moved.
6. **Security boundary.** What each process runs under `restricted`, its network senders and receivers, and where it
   runs code it does not trust. A pod passes `restricted`, or the move carries an explicit operator-ruled deviation
   under marketplace's standards deviation clause; a review alone cannot authorise one.
7. **Predecessor exit.** Each part that leaves (compose files, scripts, units, monitoring, the old backups), its item,
   the proof that replaces a check it carried, and when the old path stops.

## Where it ends against quality's release path

[quality's release path](https://github.com/overnightworks/quality/blob/main/docs/release.md) ends at a released tag and a pushed, attested image. From the pull request that moves the
ref on, this standard holds. A compose file used only by CI or local runs is not covered by the no-second-deploy-path rule; on the
PC, a port it publishes without an address answers on the PC itself only, on the default network and on a network created
under that default (`docs/ARCHITECTURE.md`, Trust).

Platform reports a release live when its ref's merge is on main, Flux shows the app's Kustomization (and its pull layer)
Ready at that merge or a later one, and each of the app's Deployments runs the release's digest with every replica Ready
and Available; platform's head writes that on the release item and tells the app's head. For an app where a person signs
in, the app's head then runs `mise run live:report sign-in <app>` from platform's primary checkout, which `aco land` keeps
at the landed main, and records the result line on its release item. The report reruns a red once, pushes the result to
the app's Gatus row and opens the item at the app for a red after the rerun; exit 4 means a timer or another head is
running, and the head runs it again after that run ends. A red whose line names another app's leftover goes to platform's
head.

## Live journeys

An app where a person signs in may ship journeys that platform runs on the operator's PC against the public names, never
from CI: `mise run live:check <app> --tier journeys --checkout <dir>` (`docs/operations.md`, OPS-25). Platform owns the
calling side; the app owns its journeys and declares one mise task, `live:journeys`, in its repository. Platform runs it
as `mise -C <checkout> run live:journeys --origin <origin> --storage-state <file>`.

- **Origin and file.** `<origin>` is the app client's `baseUrl` in `infrastructure/keycloak/realm.yaml` without its trailing
  slash. `<file>` is a Playwright storage state, `{"cookies": [...], "origins": []}`, holding the cookies of the run's
  sign-in only, at every host of the client's redirect URIs; session cookies have `expires: -1` and `sameSite` is `Lax`.
- **A second host.** The hosts of a client are the origins of its `redirectUris`, each with exactly one https redirect URI
  as its callback, and a client has at most two. Both serve `/auth/start` and `/auth/session`, the session route, which
  answers 204 to a session that admits and 401 otherwise; only the host at `baseUrl` serves the sign-out, `/logout`. A
  client with a second host declares `backchannel.logout.url`, since that host has no sign-out and its session ends
  through Keycloak's back-channel when the run ends the person's sessions. The command signs in at the second host through
  Keycloak's single sign-on, with no second form, reads 204 from its session route and reads it back as 401 after the
  back-channel. Its redirect URI is all a second host needs to be checked.
- **Exit codes.** 0 means every journey passed, 1 one failed, and 3 skipped for a precondition the app names. Any other
  exit is red. Platform reads only the exit code; a report stays the app's own, in its checkout.
- **Without the file.** The task fails loud, with a non-zero exit and no journey run, when `--storage-state` is missing or
  names no readable file: CI never has that file.
- **Output.** Its stdout and stderr go to `/dev/null`. It still prints codes and counts only, since its report is what an
  agent reads.
- **Copies.** The app keeps no copy of the file, and no trace, video or report that holds a cookie, outside a git-ignored
  directory of its checkout.
- **Environment.** The command passes the task only `HOME`, a `PATH` of `/usr/bin:/bin` and `LANG`: no password, no
  `KUBECONFIG`, no runtime directory and no platform variable. The app's own mise supplies its tools and adds its task
  variables, and the caller prepares the checkout, which the command never changes.
- **Limits.** The task runs in a session of its own inside probe-run's cap, which ends it and every process it
  started.

## The GPU

The platform's node offers its one card to Kubernetes as `nvidia.com/gpu: 1`, through the RuntimeClass `nvidia` and
NVIDIA's device plugin, with no time-slicing or sharing. The card has one user at a time, songmaker's GPU worker or
speech's GPU voice, chosen live by `mise run gpu:use` and not in Git; `docs/operations.md` owns the switch and the bridge
that keeps speech answering through a GPU release.
