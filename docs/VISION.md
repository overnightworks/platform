# Platform vision

## What it does

- Runs every app of the operator on his one PC from one description kept in Git, on standard tools others maintain.
- A fresh PC reaches that whole state with one command and his one secret key.
- Every change, an app's new version included, is a pull request; undoing a change is reverting its pull request.
- A new app release can be live within minutes: the release opens that pull request, and its merge deploys it.
- Only versions the operator released start, and the server itself proves that each one is his.
- Every app runs live only by the one standard the platform owns; none keeps a deploy path of its own.
- Every app and service is built so that several pods of it can serve at once and any pod can be replaced at any moment;
  its truth lives in its store, never in a pod.
- Every app's data, database and files alike, is backed up the same way: on Sundays, with one retention and one restore
  test; the app only names what is kept.
- No log line is kept longer than 30 days; the shared privacy text names each period, and every app keeps to it.
- All apps share one imprint, one privacy notice and one set of terms, built from shared sections and each app's own
  part; an app links them and never copies them.
- One command exports a person's data from every app, and one erases it; after a restore the erasure runs again, so no
  list of erased people is kept.
- Every app signs people in through one shared account service and admits only those the operator lets in; no app has
  its own passwords or an open sign-up.
- Apps reach AI models only through one shared gateway, which holds each app's and each person's budget. An admin's AI
  budget is unlimited, granted by one command per admin.
- An app that wants video embeds a room of the fleet's one video app for the people it names and builds none.
- A worker that runs code or models its app does not trust, in any app, can reach nothing but its own app: it has no
  network link, or one that kernel filter rules and a NetworkPolicy limit to replies to that app's web. The one worker
  with the link is presentator's build worker (ruled in #589); what the others need they get beforehand.
- When something fails, or an access key nears its expiry, the operator gets one mail, and one more once it has
  recovered.
- Every secret has one store, chosen by its owner, and none lives in this repository.
- The security and merge settings of every fleet repository are declared and applied here; nothing ever deletes a
  repository, and a change that brings a new severe security alert is not merged.

## Who uses it today

- The operator, who decides what it runs, and the agents that build and run it.
- The apps it runs, HopIn among them as the fleet's one video app.
- Every app for its legal pages and every fleet repository for its GitHub settings, though no manifest shows it.

## Deliberate non-goals

- No tool of its own where a maintained one does the job.
- Not an app and no home for libraries: it holds no app code, and libraries release through their own path.
