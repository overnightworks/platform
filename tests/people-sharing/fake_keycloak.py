# ruff: noqa: T201 - the program's one output owner
"""A stand-in for the parts of Keycloak's API that people-sharing reads, for
tests/people-sharing/the_list_holds_only_a_whole_read_of_the_realm.sh.

Usage: fake_keycloak.py <state file> <request log>
Writes the loopback port it listens on as its first line, then serves until it is ended. It reads the state file anew for
every request: realm, client_id, client_secret, issuer, profile_attributes, users (id, username, email, enabled,
attributes), agent_members (user ids) and fault. It logs one line per request, the method and the path with its query.
The attribute search ignores case, as Keycloak's does, and a listing pages by first and max.

Faults: second_user_page_fails, user_page_repeats (the second page holds the first page's accounts again),
count_is_one_higher, second_member_page_fails, token_refused (the sign-in and every read answer 401).
"""

import base64
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

STATE_FILE, REQUEST_LOG = Path(sys.argv[1]), Path(sys.argv[2])
GROUP_ID = "agents-group"


def encoded(claims):
    return base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=")


def access_token(state):
    # The name's bytes put characters of the URL alphabet into the payload, which plain base64 does not decode.
    return ".".join([encoded({"alg": "none"}), encoded({"iss": state["issuer"], "name": "~~~???>>>"}), "signature"])


def holding(state, query):
    attribute, wanted = query["q"][0].split(":", 1)
    return [user for user in state["users"] if any(value.lower() == wanted.lower() for value in user["attributes"].get(attribute, []))]


def page(entries, query):
    first, size = int(query["first"][0]), int(query["max"][0])
    return entries[first : first + size]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *arguments):
        pass

    def answer(self, status, body):
        payload = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def record(self):
        with REQUEST_LOG.open("a") as log:
            log.write(f"{self.command} {self.path}\n")
        return json.loads(STATE_FILE.read_text())

    def do_POST(self):
        state = self.record()
        form = parse_qs(self.rfile.read(int(self.headers["Content-Length"])).decode())
        sent = (form.get("client_id"), form.get("client_secret"))
        expected = ([state["client_id"]], [state["client_secret"]])
        if self.path != f"/realms/{state['realm']}/protocol/openid-connect/token" or sent != expected or state["fault"] == "token_refused":
            self.answer(401, {"error": "unauthorized_client"})
            return
        self.answer(200, {"access_token": access_token(state), "expires_in": 300})

    def do_GET(self):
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
            self.answer(200, len(holding(state, query)) + (state["fault"] == "count_is_one_higher"))
        elif path == "users":
            self.users(state, query)
        elif path == "group-by-path/agents":
            self.answer(200, {"id": GROUP_ID, "path": "/agents"})
        elif path == f"groups/{GROUP_ID}/members":
            self.members(state, query)
        else:
            self.answer(404, {"error": "no such path"})

    def users(self, state, query):
        second = int(query["first"][0]) > 0
        if second and state["fault"] == "second_user_page_fails":
            self.answer(500, {"error": "unknown_error"})
            return
        found = holding(state, query)
        answered = page(found, query)
        if second and state["fault"] == "user_page_repeats":
            answered = found[: len(answered)]
        self.answer(200, answered)

    def members(self, state, query):
        if int(query["first"][0]) > 0 and state["fault"] == "second_member_page_fails":
            self.answer(500, {"error": "unknown_error"})
            return
        by_id = {user["id"]: user for user in state["users"]}
        self.answer(200, page([by_id[member] for member in state["agent_members"]], query))


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()
