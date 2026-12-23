# The people routes

Reference for the builder of an app that keeps data about people, and of whoever calls the routes. Question answered:
what must my app's admin API answer so that one person can be exported and erased.

An app that keeps a person's data answers the two routes below, and the caller drives every such app through them.
This document is the contract; an app's own document states only what its data adds (kinds, withheld secrets, copies it
cannot trace).

## Target and caller

- **Target.** `{subject}` is the person's Keycloak `sub`, compared exactly. It is the one person id: with the issuer,
  the realm's `sub` is the pair (`iss`, `sub`) that agents' `Principal` carries, so a call that names a person by the
  id the app keeps names the person by this `sub`. An agent with an account of its own is a target like a person:
  `{subject}` is then its service account's `sub`, and the app exports and erases its items as any account's. A lookup
  by `{subject}` never creates an account in the app. An app erases only the subject it is asked for: it removes that
  subject wherever its own rows hold it, an agent's recorded owner included, and never erases another account because
  of it.
- **Caller.** A person with an admin right, using their own access token or, where the app admits only browser
  sessions, their signed-in admin browser session. The token authenticates the caller and never names the target. The
  app checks a token in this order:
  1. the signature verifies with the realm's keys and the token is within its lifetime (`exp`, and `nbf` when present);
  2. the issuer is the realm's;
  3. the JWT header `typ` is `at+jwt` or `application/at+jwt` (RFC 9068);
  4. `aud` names exactly the app's own client, and no other app or Keycloak's `account`;
  5. `azp` is a client id the app's configuration allows.

  A missing token or any failure among these answers `401`. A valid token whose `groups` hold neither `/apps/<app>/admin`
  nor a group below it (subgroups count, as in the browser login) answers `403`. There is no standing secret for these
  routes. The app's own record of an erasure names neither the caller nor the person; who ran it is the caller's and
  the identity provider's record.
- A request to these routes never creates or provisions an account, neither the caller's nor the target's.
- An app that admits only browser sessions says so in its own document, and an access token cannot call it.
- Every answer carries `Cache-Control: no-store`.
- **An unreachable store.** When the app cannot reach its store before the route has read or changed anything, the
  route answers `503` with `Retry-After`, deletes nothing and sends no body of the shapes below; the caller repeats it
  later. An export that has begun streaming its ZIP cannot change its status: a store lost then ends the stream, and the
  caller treats a ZIP without a complete `export.json` as failed. An erasure answers `503` only before it blocks or
  cancels any work; a store lost after that answers as the Leftovers rule says (`500`), never `503`, since a `503`
  promises that nothing changed. An unknown subject whose store cannot be reached answers `503`, since the app cannot
  know the subject is unknown; a bad `dry_run` answers `422` before the store is reached, so `422` wins over `503`.

## Export

`GET /api/admin/people/{subject}/export` answers a ZIP with `export.json` at its root and the files under `files/`.
The ZIP may stream. `export.json` has these shared keys; everything else is the app's own.

| Key | Content |
|---|---|
| `people_export` | the shape version, the integer `1` |
| `app` | the `<app>` of `/apps/<app>` |
| `subject` | the `sub` |
| `exported_at` | RFC 3339 in UTC with `Z`, whole seconds |
| `data` | the person's data, its structure owned by the app |
| `files` | list of `{path, kind, bytes}`, one per file under `files/`; `path` is relative to the ZIP's root (`files/...`); `[]` when the app has no files |
| `withheld` | list of `{kind, count, reason}`; `reason` is `secret` or `others` |

What the export leaves out (a secret, or data that belongs to other people) is listed in `withheld`, never dropped
silently; a short-lived copy (Short-lived copies, under Erase) is the one thing left out unlisted. An unknown subject answers `200` with empty `data`, `files` and `withheld`, never `404`.

## Erase

`DELETE /api/admin/people/{subject}` erases the person. With `?dry_run=true` it changes nothing and answers what the
erasure would do; without `dry_run` it erases. Both answer one body:

```json
{"people_erasure": 1, "app": "songmaker", "subject": "3f6c2a7e-...", "dry_run": true,
 "kinds": [{"kind": "song", "count": 12}, {"kind": "generation_audio", "count": 40, "bytes": 412000000}],
 "affects_others": [{"kind": "playlist_entry", "count": 3, "action": "delete"}]}
```

`kinds` counts what belongs to the person. `bytes` is optional: an app gives it where files are involved and can
measure it cheaply. The caller judges completion by the counts. `affects_others` counts what the erasure changes in
what other people keep or take part in: an object they lose, an activity that ends for them, a record they keep with
the person's part redacted. It is `[]` where nothing is. An app counts under `kinds` and `affects_others` only what
still names the person, by subject or by a name the app copied (a field the app filled with the person's name, never a
search of free text for that name), so a second dry run reads zero in both lists. In a real erasure `dry_run` is
`false` and the counts are what was removed or redacted.
`people_erasure` is the integer `1`.

- `kinds[].kind` and `withheld[].kind` are the app's own lowercase words.
- `affects_others[].action` is `delete` (others lose an object that is deleted, a shared one included), `end` (an
  activity others take part in ends, such as a hosted call), or `redact` (others keep a record, and the person's part in
  it is removed or replaced by a neutral mark, such as a finished game record). That the person leaves a live activity
  which goes on (a guest leaves a call, a player is stood up from a live table) is not counted under `affects_others`
  when nothing the others keep names the person afterwards: the person's part in it counts under `kinds`. What the
  others keep that still named the person is `redact`, even while the activity goes on.
  An agent's row that held the person as its recorded owner is such a record, kept by another account, so removing the
  owner counts as `redact`.

Rules:

- **Idempotent.** An unknown subject answers `200` with zero counts, never `404`.
  Running an erasure twice leaves the second run at zero. With the store unreachable the subject is not known to be
  unknown and the erasure answers `503`.
- **Leftovers.** When the erasure leaves something behind, it answers `500` with the same body and one more key,
  `leftover`: a list of `{kind, count, path}`, where `path` is relative to the app's data volume. A path may contain the
  subject's internal id, never a name, an email or file content. A complete erasure has no `leftover` key and answers
  `200`. Where nothing nameable is left (an object store that did not delete a run), `leftover` is `[]`; a failed step
  that builds no body answers a plain `500`. A repeat finishes the erasure.
- **Files before rows.** Delete the files before the rows that locate them, or keep them findable through a
  per-person directory, so an interrupted run can be repeated and still finds everything.
- **Running work.** Running work is work the app itself runs for the person and that could write the person's data
  after the erasure counted it. The erasure first stops new work for the person from starting and cancels queued and
  retrying work for the person (cancelled, not paused). The block holds until the erasure has answered; a `409` lifts
  it. The caller switches the person's sign-in off before the erasure, so the app's block only has to bridge the
  erasure itself. Work that ends by itself within 60 seconds may be waited for; otherwise the app answers `409` with
  `Retry-After` and deletes nothing. The `409` body is `{"people_erasure": 1, "app": ..., "subject": ..., "busy": [{"kind": ..., "count": ...}]}`.
  A dry run never waits and never changes anything: it lists running work as a kind. The person's part in
  an activity with others (a hosted call, a seat at a table) is none and never answers `409`. Work the app runs for
  the person inside such an activity ends with the person's part: a real erasure takes the person out before it
  counts, so the activity holds and writes nothing of the person afterwards, a dry run counts what it would take under
  `kinds`, as any other item, never as `busy`, and the erasure may wait up to 60 seconds for a step in flight and
  otherwise cancels it with the person's part. An activity that thereby ends for the others is counted as `end`.
- **Backups.** The routes act on the live store and count no backup. What an erasure removed stays in what the backup
  component copied (the database's dump, a claim a layer names, a bucket a layer declares) until its prune drops the
  snapshots that hold it. [`personal-data.md`](personal-data.md) (The backup component) states that prune and
  [`app.md`](app.md) (Provided for an app's database) what is copied; an app's own document points there and states
  no period of its own, and the privacy text names the period. After a restore the erasure runs again.
- **Sessions.** The app ends the person's sessions itself; it does not rely on Keycloak's logout.
- **Copies the app cannot trace** (for example lines already delivered to other participants' in-memory buffers) are
  not counted; the app's own documentation names them.
- **Short-lived copies.** An app's copy of data that another app owns, which ends by itself within five minutes, is in
  neither the export, `withheld` included, nor the counts of `kinds` and `affects_others`; an erasure still drops it. A
  copy kept longer, such as one held for a whole session, falls under the rules above like any other data.
- **Audit rows and logs.** Audit rows in the app's database about the person are exported (withheld with reason
  `others` where they name another person) and erased. Server logs are neither exported nor erased by these routes.
- **An app without durable data** still answers every route: the export lists what it holds in memory (a short-lived copy aside, under Erase), the erasure
  removes it and answers zeros when nothing is held. A restart is not an erasure.
- **A bad `dry_run`.** `dry_run` absent is a real erasure. Given once with exactly `true` or `false`, it is a dry run
  or a real erasure. Any other value (empty, `1`, `True`, a repeated parameter) answers `422` and deletes nothing. It is
  checked before the store is reached, so `422` wins over `503`.

## Versioning

Both shapes (`people_export`, `people_erasure`) start at the integer `1`. A new key may be added without a version
change, and readers ignore keys they do not know. A new word in a listed value (`action`, `reason`) may be added the
same way, and a reader shows a word it does not know as it is. Renaming or removing a key, or changing the meaning of a
key or of a word, bumps the integer.
