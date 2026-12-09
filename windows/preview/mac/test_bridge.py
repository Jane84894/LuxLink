import http.client
import json
from pathlib import Path
import ssl
import subprocess
import tempfile
import threading
import unittest

from bridge import Monitor, NotReady, Restore, Server, read_token


class FakeDisplays:
    def __init__(self):
        self.rows = [Monitor(2, 25001, 12294, 10)]
        self.internal = True
        self.ids = {1}

    def known(self):
        return self.rows

    def active(self):
        return self.internal, self.ids


class RestoreTests(unittest.TestCase):
    def setUp(self):
        self.displays = FakeDisplays()
        self.time = 0
        self.calls = []

    def sleeper(self, amount):
        self.time += amount

    def restore(self, invoke):
        return Restore(self.displays, invoke, timeout=2,
                       monotonic=lambda: self.time, sleep=self.sleeper)

    def test_restore_rematches_display_id(self):
        def invoke(m, timeout):
            self.calls.append(m.id)
            self.displays.rows = [Monitor(5, m.vendor, m.model, m.serial)]
            self.displays.ids.add(5)
        self.restore(invoke)()
        self.assertEqual([2], self.calls)
        self.assertGreaterEqual(self.time, 0.75)

    def test_already_active_does_not_call_helper(self):
        self.displays.ids.add(2)
        self.restore(lambda *_: self.fail("helper called when already active"))()

    def test_accepted_helper_is_not_readiness(self):
        calls = []
        with self.assertRaises(NotReady):
            self.restore(lambda *_: calls.append(True))()
        self.assertEqual([True], calls)

    def test_ambiguous_matches_are_refused(self):
        self.displays.rows.append(Monitor(3, 25001, 12294, 11))
        with self.assertRaises(NotReady):
            self.restore(lambda *_: self.fail("helper called with ambiguous monitor"))()

    def test_built_in_unavailable_is_refused(self):
        self.displays.internal = False
        with self.assertRaises(NotReady):
            self.restore(lambda *_: self.fail("helper called without active built-in monitor"))()

    def test_foreign_reenumeration_is_not_readiness(self):
        def invoke(m, _):
            self.displays.rows = [Monitor(5, m.vendor, m.model, 987)]
            self.displays.ids.add(5)
        with self.assertRaises(NotReady):
            self.restore(invoke)()


class HttpsTests(unittest.TestCase):
    def setUp(self):
        self.calls = 0
        self.ready = True
        self.token = "1" * 64
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.cert = root / "cert.pem"
        self.key = root / "key.pem"
        subprocess.run(["openssl", "req", "-new", "-x509", "-nodes", "-newkey", "rsa:2048",
                        "-subj", "/CN=127.0.0.1", "-addext", "subjectAltName=IP:127.0.0.1",
                        "-days", "1", "-keyout", self.key, "-out", self.cert],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(self.cert, self.key)
        self.server = Server(("127.0.0.1", 0), ctx, self.token, "127.0.0.1", self.restore)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def restore(self):
        self.calls += 1
        if not self.ready:
            raise NotReady("test helper never achieved active")

    def request(self, path="/v1/restore", method="POST", authorized=True, body=None):
        ctx = ssl.create_default_context(cafile=str(self.cert))
        c = http.client.HTTPSConnection("127.0.0.1", self.server.server_port, context=ctx, timeout=4)
        try:
            c.request(method, path, body=body, headers={"Authorization": f"Bearer {self.token if authorized else 'wrong'}"})
            response = c.getresponse()
            raw = response.read()
            return response.status, json.loads(raw) if raw else None
        finally:
            c.close()

    def test_verifiable_active_reply(self):
        self.assertEqual((200, {"state": "active"}), self.request())
        self.assertEqual(1, self.calls)

    def test_wrong_auth_route_method_body_fail_closed(self):
        self.assertEqual(401, self.request(authorized=False)[0])
        self.assertEqual(404, self.request(path="/v1/restore?command=anything")[0])
        self.assertEqual(405, self.request(method="GET")[0])
        self.assertEqual(400, self.request(body=b'{"display":3}')[0])
        self.assertEqual(0, self.calls)

    def test_not_ready_is_not_success(self):
        self.ready = False
        self.assertEqual((503, {"state": "not_ready"}), self.request())


class TokenTests(unittest.TestCase):
    def test_token_requires_private_regular_file(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "token.txt"
            p.write_text("a" * 64 + "\n")
            p.chmod(0o644)
            with self.assertRaises(ValueError):
                read_token(p)
            p.chmod(0o600)
            self.assertEqual("a" * 64, read_token(p))
            alias = p.with_name("alias")
            alias.symlink_to(p)
            with self.assertRaises(OSError):
                read_token(alias)


if __name__ == "__main__":
    unittest.main()
