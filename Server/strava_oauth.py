"""Pacefolio's secret-bearing OAuth exchange. Run behind an HTTPS reverse proxy."""
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import re
import secrets
import threading
import time
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

TOKEN_URL = "https://www.strava.com/oauth/token"
PROOF = re.compile(r"^[a-f0-9]{64}$")
NONCE = re.compile(r"^[A-Za-z0-9_-]{40,128}$")


class Exchanges:
    def __init__(self):
        self.lock = threading.Lock()
        self.pending = {}

    def begin(self, challenge):
        with self.lock:
            now = time.monotonic()
            self.pending = {key: value for key, value in self.pending.items() if value[1] > now}
            if len(self.pending) >= 512:
                return None
            state = secrets.token_urlsafe(32)
            self.pending[state] = challenge, now + 300
            return state

    def redeem(self, state, verifier):
        with self.lock:
            prior = self.pending.get(state)
            challenge = hashlib.sha256(verifier.encode("ascii")).hexdigest()
            if not prior or prior[1] <= time.monotonic() or not secrets.compare_digest(prior[0], challenge):
                return False
            del self.pending[state]
            return True


EXCHANGES = Exchanges()


class Handler(BaseHTTPRequestHandler):
    # No access logs or raw OAuth payloads.
    def log_message(self, *_args):
        pass

    def reply(self, status, values):
        body = json.dumps(values).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= 4096:
                return self.reply(400, {"error": "invalid_request"})
            body = json.loads(self.rfile.read(size))
            if not isinstance(body, dict) or any(not isinstance(value, str) for value in body.values()):
                return self.reply(400, {"error": "invalid_request"})
            if self.path == "/oauth/prepare":
                challenge = body.get("challenge", "")
                if not PROOF.fullmatch(challenge):
                    return self.reply(400, {"error": "invalid_challenge"})
                state = EXCHANGES.begin(challenge)
                if not state:
                    return self.reply(429, {"error": "try_later"})
                return self.reply(200, {"state": state})
            if self.path == "/oauth/exchange":
                verifier, state, code = (body.get(key, "") for key in ("verifier", "state", "code"))
                if not NONCE.fullmatch(verifier) or not NONCE.fullmatch(state) or not code or len(code) > 256:
                    return self.reply(400, {"error": "invalid_exchange"})
                if not EXCHANGES.redeem(state, verifier):
                    return self.reply(400, {"error": "invalid_state"})
                return self.exchange({"grant_type": "authorization_code", "code": code})
            if self.path == "/oauth/refresh":
                token = body.get("refresh_token", "")
                if not token or len(token) > 256:
                    return self.reply(400, {"error": "invalid_refresh"})
                return self.exchange({"grant_type": "refresh_token", "refresh_token": token})
            self.reply(404, {"error": "unknown_endpoint"})
        except (ValueError, UnicodeError):
            self.reply(400, {"error": "invalid_request"})
        except (TimeoutError, URLError):
            self.reply(502, {"error": "provider_unavailable"})

    def exchange(self, form):
        form["client_id"] = os.environ["PACEFOLIO_STRAVA_CLIENT_ID"]
        form["client_secret"] = os.environ["PACEFOLIO_STRAVA_CLIENT_SECRET"]
        request = Request(TOKEN_URL, data=urlencode(form).encode(), method="POST",
                          headers={"Content-Type": "application/x-www-form-urlencoded"})
        try:
            with urlopen(request, timeout=10) as response:
                token = json.loads(response.read(128_000))
        except HTTPError as error:
            return self.reply(429 if error.code == 429 else 401 if error.code < 500 else 502,
                              {"error": "provider_rejected_exchange"})
        allowed = {key: token[key] for key in ("access_token", "refresh_token", "expires_at") if key in token}
        if "athlete" in token and "id" in token["athlete"]:
            allowed["athlete_id"] = token["athlete"]["id"]
        self.reply(200, allowed)


if __name__ == "__main__":
    for key in ("PACEFOLIO_STRAVA_CLIENT_ID", "PACEFOLIO_STRAVA_CLIENT_SECRET"):
        if not os.getenv(key):
            raise SystemExit(f"Missing {key}")
    server = ThreadingHTTPServer(("127.0.0.1", int(os.getenv("PACEFOLIO_OAUTH_PORT", "8765"))), Handler)
    server.serve_forever()
