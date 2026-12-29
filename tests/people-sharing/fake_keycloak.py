"""A stand-in for the parts of Keycloak's API that people-sharing reads, for
tests/people-sharing/the_list_holds_only_a_whole_read_of_the_realm.sh.

Usage: fake_keycloak.py <state file> <request log>
Writes the loopback port it listens on as its first line, then serves until it is ended. It reads the state file anew for
every request: realm, client_id, client_secret, issuer, profile_attributes, users (id, username, email, enabled,
attributes), agent_members (user ids), members_delay (the seconds a listing of the members takes) and fault. It logs one
line per request, the method and the path with its query.
The attribute search ignores case, as Keycloak's does, and a listing pages by first and max as Keycloak's does: 100
entries unless max says otherwise, and every entry for a negative max.

Faults: user_listing_fails, user_listing_repeats (one account stands in the answer twice, in place of another),
count_is_one_higher, count_is_no_number, member_listing_fails, member_listing_is_no_list, member_listing_is_cut_short
(the connection ends mid-body), token_refused (the sign-in and every read answer 401), user_switches_between_pages and
member_leaves_between_pages (the realm changes before a listing's second page).
"""

import base64
import json
import sys
import time
from http.server import ThreadingHTTPServer
from pathlib import Path
from typing import TypedDict
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "loopback"))
from quiet_handler import QuietHandler

STATE_FILE, REQUEST_LOG = Path(sys.argv[1]), Path(sys.argv[2])
GROUP_ID = "agents-group"


class User(TypedDict):
    id: str
    username: str
    email: str
    enabled: bool
    attributes: dict[str, list[str]]


class State(TypedDict):
    realm: str
    client_id: str
    client_secret: str
    issuer: str
    profile_attributes: list[str]
    users: list[User]
    agent_members: list[str]
    members_delay: float
    fault: str


Query = dict[str, list[str]]


def encoded(claims: dict[str, str]) -> str:
    return base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=")


def access_token(state: State) -> str:
    # The name's bytes put characters of the URL alphabet into the payload, which plain base64 does not decode.
    return ".".join([encoded({"alg": "none"}), encoded({"iss": state["issuer"], "name": "~~~???>>>"}), "signature"])


def holding(state: State, query: Query) -> list[User]:
    attribute, wanted = query["q"][0].split(":", 1)
    return [user for user in state["users"] if any(value.lower() == wanted.lower() for value in user["attributes"].get(attribute, []))]


def first_of(query: Query) -> int:
    return int(query.get("first", ["0"])[0])


def page(entries: list[User], query: Query) -> list[User]:
    first, size = first_of(query), int(query.get("max", ["100"])[0])
    return entries[first:] if size < 0 else entries[first : first + size]


class Handler(QuietHandler):
    def answer(self, status: int, body: object, *, cut_short: bool = False) -> None:
        payload = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload[: len(payload) // 2] if cut_short else payload)

    def record(self) -> State:
        with REQUEST_LOG.open("a") as log:
            log.write(f"{self.command} {self.path}\n")
        state: State = json.loads(STATE_FILE.read_text())
        return state

    def do_POST(self) -> None:
        state = self.record()
        form = parse_qs(self.rfile.read(int(self.headers["Content-Length"])).decode())
        sent = (form.get("client_id"), form.get("client_secret"))
        expected = ([state["client_id"]], [state["client_secret"]])
        if self.path != f"/realms/{state['realm']}/protocol/openid-connect/token" or sent != expected or state["fault"] == "token_refused":
            self.answer(401, {"error": "unauthorized_client"})
            return
        self.answer(200, {"access_token": access_token(state), "expires_in": 300})

    def do_GET(self) -> None:
        state = self.record()
        parts = urlsplit(self.path)
        query = parse_qs(parts.query)
        prefix = f"/admin/realms/{state['realm']}/"
        if self.headers["Authorization"] != f"Bearer {access_token(state)}" or state["fault"] == "token_refused":
            self.answer(401, {"error": "HTTP 401 Unauthorized"})
            return
        path = parts.path.removeprefix(prefix)
        if path == "users/profile":
            self.answer(200, {"attributes": [{"name": name} for name in state["profile_attributes"]]})
        elif path == "users/count":
            self.count(state, query)
        elif path == "users":
            self.users(state, query)
        elif path == "group-by-path/agents":
            self.answer(200, {"id": GROUP_ID, "path": "/agents"})
        elif path == f"groups/{GROUP_ID}/members":
            self.members(state, query)
        else:
            self.answer(404, {"error": "no such path"})

    def count(self, state: State, query: Query) -> None:
        if state["fault"] == "count_is_no_number":
            self.answer(200, {})
            return
        self.answer(200, len(holding(state, query)) + (state["fault"] == "count_is_one_higher"))

    def users(self, state: State, query: Query) -> None:
        if state["fault"] == "user_listing_fails":
            self.answer(500, {"error": "unknown_error"})
            return
        found = holding(state, query)
        if first_of(query) > 0 and state["fault"] == "user_switches_between_pages":
            found = found[1:] + [User({**found[0], "id": "id-yes-new"})]
        answered = page(found, query)
        if state["fault"] == "user_listing_repeats":
            answered = answered[:-1] + answered[:1]
        self.answer(200, answered)

    def members(self, state: State, query: Query) -> None:
        time.sleep(state["members_delay"])
        if state["fault"] == "member_listing_fails":
            self.answer(500, {"error": "unknown_error"})
            return
        if state["fault"] == "member_listing_is_no_list":
            self.answer(200, {})
            return
        members = state["agent_members"]
        if first_of(query) > 0 and state["fault"] == "member_leaves_between_pages":
            members = members[1:]
        by_id = {user["id"]: user for user in state["users"]}
        listed = page([by_id[member] for member in members], query)
        self.answer(200, listed, cut_short=state["fault"] == "member_listing_is_cut_short")


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_address[1], flush=True)
    server.serve_forever()
