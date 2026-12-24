# Runbook: restore a database

Symptom: a namespace's Postgres must return to its latest backup, or a restored copy must prove an upgrade.
Impact: the namespace's writers stop, and its Flux Kustomization stays suspended until the load converges.

## Check

1. After a load, so that the new data is backed up and proven the same hour and not on the next schedule, an agent:
   `mise run backup:now <namespace>`. A layer with the PreBackupPod `files` first has its claim and bucket copies seeded,
   in the Pod `backup-seed` without the Backup's deadline; it refuses while another run's seed lives and a copy that would
   cross the node's eviction margin, making no Backup. It then takes one Backup from the namespace's Schedule `postgres`, then
   runs its CronJob `restore-test` as a Job, and prints each object's name and
   outcome; it ends non-zero naming the Backup, the seed or the Job that failed. It refuses, creating nothing and saying what to do,
   a namespace without exactly one of those Schedules or without the CronJob. It deletes only its own seed Pod and an ended one an
   earlier run left, and prunes nothing; the Backup and the Job stay for `kubectl describe`.

## Fix

1. An agent: `mise run backup:fetch <namespace> <file>`. It writes the latest dump to a new file at 0600 and refuses a
   file that exists. A relative file is in the caller's directory, and one inside the repository's checkout is refused,
   here and by step 2, since a dump holds a whole database and the repository is public.
2. After the operator's yes to this load and to deleting the sessions it brings back (step 4), an agent:
   `mise run db:load-dump --compare <namespace> <file>`. In one transaction it replaces everything the app's role owns
   in the database with what the dump holds, so nothing a newer version added stays, and it also drops another owner's
   objects that depend on the app's, such as a view; it verifies every table against the dump and only then resumes
   Flux. It refuses a Kustomization that is already suspended, except a claim layer's (step 3). Before the load it waits
   up to `DB_LOAD_DUMP_ALONE_SECONDS` seconds, 120 when unset, for other sessions to leave the database, and for a
   `psql` or `pg_restore` still running in the Postgres container, connected or not; when one stays, it loads nothing
   and refuses, resuming Flux unless the Kustomization was already suspended. The agent runs it in the background
   without a time limit of its own: a time limit ends it with a TERM, which during the restore can leave the outcome
   unknown and the app down although the data is unchanged.
3. For a namespace whose layer declares a claim (songmaker's audio files), step 2 also restores the claim, and the
   bucket where the layer declares one, of the staging snapshot whose MANIFEST holds the dump's sha256: the same
   command, with the dump of step 1. Everything happens inside the cluster, in the Pod `db-load-snapshot`; no file of
   the claim or the bucket passes through this machine. Before any change it refuses a dump of no staging snapshot (a
   `pg_dump` of the live database is one), a node with too little free disk for the load, `--empty-bucket` on a layer
   without a bucket and `--resume`. After the database is verified, the claim is made equal to the snapshot's and
   compared with MANIFEST, the bucket is copied from the snapshot and compared by content, and only then does Flux
   resume; the load then names `mise run backup:now <namespace>`, since every restored object has a new server time. A
   restore puts back each object's key and bytes, not its Content-Type (rclone guesses it from the extension), its user
   metadata or its server time. A bucket that holds objects refuses the load before the database changes; the flag
   `--empty-bucket` deletes them first, after the claim, irreversibly. So before a load with that flag, in this order:
   fetch the dump to load (step 1, which reads only the latest dump), `mise run backup:now <namespace>`, fetch the new
   latest dump to another file as the rollback source, then load. Rolling back is loading that dump with
   `--empty-bucket`; the window lasts until the next Sunday 03:30 prune forgets its snapshot. Do not load at Sunday's
   backup time: a Backup that runs during the load stages a half-loaded claim or bucket into the newest snapshot.
4. A load brings back every sign-in session that ended since the dump, so a signed-out browser or a blocked session is
   valid again. Once the app runs again after a load that committed, or may have (a HUP, a resume of step 5 without a
   verification, or a manual `flux resume`), an agent deletes the sessions with the app's own statement, and everybody
   signs in once more. The app's documents name the statement (songmaker: `docs/security.md`, "Restores and older
   versions"); where they name none, the app's head gives it before the load. It runs on the namespace's database as
   the bootstrap role, which the container's local trust admits without a credential:
   `kubectl --namespace <namespace> exec --stdin postgres-0 --container postgres -- psql --username=postgres --no-psqlrc --set=ON_ERROR_STOP=1 --dbname=<namespace>`,
   with the statement on stdin.
5. After a hard kill of step 2 and the operator's yes to resuming without a verification, an agent:
   `mise run db:load-dump --resume <namespace>`. It verifies nothing. A claim layer's load has no resume: it stays
   suspended with its writers at 0, and the same command, run again, deletes an earlier loader Pod and converges, with
   `--empty-bucket` once the bucket may hold part of the load. When the source itself cannot converge (a bad dump), the
   operator's yes to resuming without it is `kubectl --namespace <namespace> delete pod db-load-snapshot
   db-load-source --ignore-not-found`, then `flux resume kustomization <namespace>` by hand. A loader that is left
   behind ends by itself after its deadline.

6. For the namespace `keycloak`, the load scales `people-sharing` to 0 with the other Deployments, and since it declares
   no replicas it stays there: places that hold a realm agent close and public views are refused. Starting it serves the
   restored choices in both directions. A `yes` given after the dump reads as `no` again, which a reader takes as that
   person's switch and erases on; a `no` given after it reads as `yes` again, so agents hear that person again. So the
   erasures made since the dump run again first, and the operator decides whether the restored choices stand or are
   cleared. After that decision, an agent: `kubectl --namespace keycloak scale deployment people-sharing --replicas=1`.

Rollback: a load whose restore failed or was interrupted resumes Flux itself once the data reads as before, except
a claim layer's load, which stays suspended for its re-run. A dump older than one of the layer's key tables fails this
way, and needs the version that made it. The bucket is unchanged until the load deletes its objects;
from then on it returns only to a staging snapshot, the one loaded or one taken before the load (step 3). A
verified load whose resume or rollout then failed names that: finish by hand, never load again. A
load that committed is undone only by loading another dump; no command dumps the current state first, so the dump
that serves is a dump fetched before the load, other than the one loaded.

HUP and a closed terminal end a load as Ctrl-C does, but nothing can then say how it ended; once the task's processes
are gone, `flux get kustomization <namespace>` shows it. Suspended means Escalate, for a claim layer step 5. Not
suspended means that the app runs, on the old data or on the verified dump, and nothing tells which: the operator decides
whether step 2 runs again, since it replaces everything the app wrote since. Either way step 4 applies once the app runs
again, since a load that may have committed brought the sessions back.

### Back to an older version

Before a release whose way back is this one, an agent: `mise run backup:now <namespace>`, then
`mise run backup:fetch <namespace> <file>`, which reads only the latest dump. A claim layer's dump loads only while its
staging snapshot exists, which the next Sunday 03:30 prune can end. On the way back, in this order:

1. No job of the app runs or waits, for songmaker no generation and no training, which the app's head confirms by a
   count. The Deployments stay up.
2. An agent: `mise run backup:now <namespace>`, then `mise run backup:fetch <namespace> <second file>`, the way forward
   again. Then it asks the operator's yes to the whole way back, its load and the deletion of Fix step 4 included, since
   step 3 already takes an app down whose old version refuses the newer schema; after a no nothing has changed.
3. A pull request that reverts the whole release bump, its `key-tables` included. Flux is not suspended by hand, since it
   must still apply the old version and the load refuses a suspended layer without a claim.
4. Wait until `kubectl --namespace <namespace> get deployments --output wide` names the old version everywhere. From here
   an app whose old version refuses the newer schema, as songmaker does, is down.
5. Under the yes already given, the load of Fix steps 2 and 3 of `<file>`, the first file, fetched before the release,
   with `--compare`, for a layer with a bucket also `--empty-bucket`; it suspends Flux itself and resumes it on the old
   version. If it fails within two minutes of step 4, repeat it once: the container may still see the newer
   `key-tables`. Then Fix step 4: the agent takes the statement for the older version from the app's current
   documents (its main), since the older version may keep its sessions in another table.
6. No release bump until a repaired release exists.

A load before step 4 is done lets the newer version migrate the old data again as Flux resumes, which is right only for a
restore that keeps the running version. If the load fails, the old version cannot start on the newer data: repeat the
load, or revert the revert.

## Escalate

The load reports that whether it changed the data is unknown, that the loaded data is not verified, or a table that
`DIFFERS`: it stays suspended with its writers at 0 and names `--resume`. The operator decides before anyone resumes it.
The runner reads only what the command prints, never the dump or `<file>.load.log`, since a COPY error there quotes a
row.

## Ruled

This section holds ruled sentences.

- `mise run backup:fetch`: It prints only names and sizes, since a dump holds keys and hashes.
- `mise run backup:now`: It prints only names and outcomes, never a log body.
- `mise run db:load-dump`: It prints names, counts and outcomes, never a row, since a dump holds keys and hashes.
