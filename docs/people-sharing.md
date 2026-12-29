# The list of who says yes to agents

Reference for the builder of an app that reads the list. Question answered: what does the list hold, and what may my app
conclude from it.

Each person's choice to share places with agents is the realm attribute `share_with_agents`, `yes` or `no`, which only
an administrator reads and writes, writing it with `mise run keycloak:share-with-agents <username> <yes|no>`; unset
counts as `no`. `people-sharing` reads the realm and serves the list derived from it. It decides nothing: the reader
does. `agents.sharing` parses the list and `agents.sharing_fetch` fetches it.

## Address

`GET http://people-sharing.keycloak.svc.cluster.local:8080/sharing.json`, inside the cluster only. The ingress rule of
the NetworkPolicy `people-sharing` names who reads. An app is wired by that rule, by the egress of its own
NetworkPolicy and by its configuration naming the address. The route answers `503` until the first complete read of
the realm.

## Format

```json
{"version": 1, "issuer": "<the realm's iss>", "valid_until": "<RFC 3339 UTC>",
 "agents": ["<sub>"], "public": ["<sub>"], "agent_accounts": ["<sub>"]}
```

- `issuer`: the `iss` of the realm's tokens. A reader compares it with the issuer it is configured with and refuses a
  list of another.
- `agents`: the accounts whose choice is `yes`. A disabled account stays in it, so switching an account off, which can
  be undone, never reads as that person's `no`.
- `public`: the accounts whose switch for being public is on. It is empty, since no account has that switch.
- `agent_accounts`: the service accounts in `/agents`, the realm's agents. Keycloak names a service account
  `service-account-<client id>`, and that name tells it apart. A person who stands in `/agents` is not in it, so their
  own choice still counts. A read writes no list when a member of `/agents` has no name, or when `/agents` has members
  and none of them is a service account.

A reader ignores a key it does not know and refuses a version it does not know, loud.

## Numbers

- `people-sharing` reads the realm every 5 seconds.
- A reader fetches the list at least every 5 seconds.
- `valid_until` is the start of the last complete read of the realm plus 60 seconds. A reader refuses as malformed a
  list whose `valid_until` lies more than 60 seconds past its fetch.

So a switch to `no` leaves every copy within about 10 seconds, and when the reads fail while the list is still served,
every copy expires within about 65 seconds.

## What a reader concludes

Only an unexpired list of a known version that omits a `sub` means that account is `no`. No valid list means unknown:
it closes places and ends public views, and erases nothing. A read that fails writes no list, so the last one ages into
that.

- A place holds a realm agent only while every party whose `sub` is not in `agent_accounts` is in `agents`, so two
  agents do not refuse each other. A person's own agent counts as its person.
- An item is public only when every person it stands at is in both `agents` and `public`.
- A reader that erases on a valid list that newly omits a person closes the place first, then erases that person's rows
  up to that moment.

A caller that shows its own token is an agent when the token's `groups` claim holds `/agents`, list or no list.
`agent_accounts` decides for a party the app knows only by its `sub`.

## When it stops

A list that no longer advances shows as agents leaving and public links ending; no alert watches it. Restarting the
`people-sharing` pod ends a stuck poll, and every request of the poll has a time limit. A Keycloak restart that lasts
longer than the 60 seconds closes every place until the first new list.
