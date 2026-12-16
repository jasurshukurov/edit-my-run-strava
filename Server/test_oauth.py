import hashlib
from http.server import ThreadingHTTPServer
import json
import threading
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.parse import parse_qs
from urllib.request import Request, urlopen

from strava_oauth import Exchanges, Handler


class ExchangeTests(unittest.TestCase):
    def test_verifier_bound_state_is_single_use(self):
        exchange = Exchanges()
        verifier = "a" * 64
        state = exchange.begin(hashlib.sha256(verifier.encode()).hexdigest())
        self.assertFalse(exchange.redeem("unknown", verifier))
        self.assertFalse(exchange.redeem(state, "b" * 64))
        self.assertTrue(exchange.redeem(state, verifier))
        self.assertFalse(exchange.redeem(state, verifier))

    def test_expired_state(self):
        exchange = Exchanges()
        verifier = "b" * 64
        with patch("strava_oauth.time.monotonic", return_value=100):
            state = exchange.begin(hashlib.sha256(verifier.encode()).hexdigest())
        with patch("strava_oauth.time.monotonic", return_value=401):
            self.assertFalse(exchange.redeem(state, verifier))

    def setUp(self):
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.02})
        thread.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def post(self, path, **body):
        url = f"http://127.0.0.1:{self.server.server_port}/oauth/{path}"
        request = Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
        with urlopen(request, timeout=10) as response:
            self.assertEqual(response.headers["Cache-Control"], "no-store")
            return json.load(response)

    @patch.dict("os.environ", PACEFOLIO_STRAVA_CLIENT_ID="123", PACEFOLIO_STRAVA_CLIENT_SECRET="mock-secret")
    @patch("strava_oauth.urlopen")
    def test_http_exchange_refresh_and_replay(self, provider):
        verifier = "c" * 64
        state = self.post("prepare", challenge=hashlib.sha256(verifier.encode()).hexdigest())["state"]
        with self.assertRaises(HTTPError) as failure:
            self.post("exchange", state=state, verifier="a" * 64, code="sample")
        self.assertEqual(failure.exception.code, 400)
        provider.assert_not_called()
        result = provider.return_value.__enter__.return_value
        result.read.return_value = json.dumps({
            "access_token": "temporary", "refresh_token": "rotating", "expires_at": 1000,
            "athlete": {"id": 12345, "firstname": "sample"},
        }).encode()
        response = self.post("exchange", state=state, verifier=verifier, code="sample")
        self.assertEqual(response["athlete_id"], 12345)
        self.assertNotIn("athlete", response)
        self.assertNotIn("client_secret", response)
        request = provider.call_args.args[0]
        self.assertEqual(parse_qs(request.data.decode())["grant_type"], ["authorization_code"])
        with self.assertRaises(HTTPError) as failure:
            self.post("exchange", state=state, verifier=verifier, code="replay")
        self.assertEqual(failure.exception.code, 400)
        self.post("refresh", refresh_token=response["refresh_token"])
        form = parse_qs(provider.call_args.args[0].data.decode())
        self.assertEqual(form["grant_type"], ["refresh_token"])
        self.assertEqual(form["refresh_token"], ["rotating"])


if __name__ == "__main__":
    unittest.main()
