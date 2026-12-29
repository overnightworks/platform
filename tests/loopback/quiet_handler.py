"""The request handler the loopback stand-ins share: a cell reads a fake's answers and files, never a request log."""

from http.server import BaseHTTPRequestHandler


class QuietHandler(BaseHTTPRequestHandler):
    def log_message(self, format: str, *args: object) -> None:
        pass
