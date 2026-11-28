# The people routes

Reference for the builder of an app that keeps data about people, and of whoever calls the routes. Question answered:
what must my app's admin API answer so that one person can be exported and erased.

An app that keeps a person's data answers the two routes below, and the caller drives every such app through them.
This document is the contract; an app's own document states only what its data adds (kinds, withheld secrets, copies it
cannot trace).

## Target and caller

- **Target.** `{subject}` is the person's Keycloak `sub`, compared exactly. It is the one person id: with the issuer,
  the realm's `sub` is the pair (`iss`, `sub`) that agents' `Principal` carries, so a call that names a person by the id
  the app keeps names the person by this `sub`. A lookup by `{subject}` never creates an account in the app.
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
silently. An unknown subject answers `200` with empty `data`, `files` and `withheld`, never `404`.

## Erase

`DELETE /api/admin/people/{subject}` erases the person. With `?dry_run=true` it changes nothing and answers what the
erasure would do. Both answer one body:

```json
{"people_erasure": 1, "app": "songmaker", "subject": "3f6c2a7e-...", "dry_run": true,
 "kinds": [{"kind": "song", "count": 12}, {"kind": "generation_audio", "count": 40, "bytes": 412000000}],
 "affects_others": [{"kind": "playlist_entry", "count": 3, "action": "delete"}]}
```

`kinds` counts what belongs to the person. `bytes` is optional: an app gives it where files are involved and can
measure it cheaply. The caller judges completion by the counts. `affects_others` counts what the erasure changes for
other people; it is `[]` where nothing is. In a real erasure `dry_run` is `false` and the counts are what was removed.
`people_erasure` is the integer `1`.

- `kinds[].kind` and `withheld[].kind` are the app's own lowercase words.
- `affects_others[].action` is `delete` (others lose an object that is deleted, a shared one included) or `end` (an
  activity others take part in ends, such as a hosted call).

Rules:

- **Idempotent.** An unknown subject answers `200` with zero counts, never `404`.
  Running it twice leaves the second run at zero.
- **Leftovers.** When the erasure leaves something behind, it answers `500` with the same body and one more key,
  `leftover`: a list of `{kind, count, path}`, where `path` is relative to the app's data volume. A path may contain the
  subject's internal id, never a name, an email or file content. A complete erasure has no `leftover` key and answers
  `200`. Where nothing nameable is left (an object store that did not delete a run), `leftover` is `[]`; a failed step
  that builds no body answers a plain `500`. A repeat finishes the erasure.
- **Files before rows.** Delete the files before the rows that locate them, or keep them findable through a
  per-person directory, so an interrupted run can be repeated and still finds everything.
- **Running work.** The erasure first stops new work for the person from starting and cancels queued and retrying work
  for the person (cancelled, not paused). The block holds until the erasure has answered; a `409` lifts it. The caller
  switches the person's sign-in off before the erasure, so the app's block only has to bridge the erasure itself. Work
  that ends by itself within 60 seconds may be waited for; otherwise the app answers `409` with `Retry-After` and
  deletes nothing. The `409` body is `{"people_erasure": 1, "app": ..., "subject": ..., "busy": [{"kind": ..., "count": ...}]}`.
  A dry run never waits and never changes anything: it lists running work as a kind.
- **Sessions.** The app ends the person's sessions itself; it does not rely on Keycloak's logout.
- **Copies the app cannot trace** (for example lines already delivered to other participants' in-memory buffers) are
  not counted; the app's own documentation names them.
- **Audit rows and logs.** Audit rows in the app's database about the person are exported (withheld with reason
  `others` where they name another person) and erased. Server logs are neither exported nor erased by these routes.
- **An app without durable data** still answers every route: the export lists what it holds in memory, the erasure
  removes it and answers zeros when nothing is held. A restart is not an erasure.
- **A bad `dry_run`.** A `dry_run` that is not a boolean answers `422` and deletes nothing.

## Versioning

Both shapes (`people_export`, `people_erasure`) start at the integer `1`. A new key may be added without a version
change, and readers ignore keys they do not know. Renaming or removing a key, or changing its meaning, bumps the
integer.
