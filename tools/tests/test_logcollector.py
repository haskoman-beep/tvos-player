"""Tests for tools/logcollector.py. Run: python3 -I -m unittest discover -s tools/tests -v"""
import hashlib, hmac, http.client, json, os, shutil, sys, tempfile, threading, time, unittest
from http.server import ThreadingHTTPServer

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import logcollector  # noqa: E402


class AnnounceCommandTests(unittest.TestCase):
    def test_prefers_avahi(self):
        cmd = logcollector.announce_command("Player-Log", 8770, which=lambda b: "/usr/bin/" + b)
        self.assertEqual(cmd, ["avahi-publish", "-s", "Player-Log", "_playerlog._tcp", "8770"])

    def test_falls_back_to_dns_sd(self):
        cmd = logcollector.announce_command("Player-Log", 8770, which=lambda b: "/usr/bin/dns-sd" if b == "dns-sd" else None)
        self.assertEqual(cmd, ["dns-sd", "-R", "Player-Log", "_playerlog._tcp", "local", "8770"])

    def test_none_without_tools(self):
        self.assertIsNone(logcollector.announce_command("Player-Log", 8770, which=lambda b: None))


# Same fixed vectors as LogSignatureTests.swift (secret "test-secret", nonce 00…01, time 1700000000, body "x").
SECRET = "test-secret"
NONCE = "00000000000000000000000000000001"
PROOF = "4a891876d9ce6cb8c6f940bda8903640f9662a4fa3110f3ca1c0aa47bdef5141"
TIMED_SIG = "f1ac4aec8b629f439a61389f8e9a336d7b3d069a2d62816f12c27864d1e849cb"
BODY = json.dumps([{"t": "2026-01-01T00:00:00Z", "s": "abc", "l": "info", "c": "test", "m": "hallo"}]).encode()


class VectorTests(unittest.TestCase):
    def test_receiver_proof_matches_swift_vector(self):
        self.assertEqual(logcollector.receiver_proof(SECRET.encode(), NONCE), PROOF)

    def test_timed_signature_matches_swift_vector(self):
        self.assertEqual(logcollector.timed_signature(SECRET.encode(), 1700000000, b"x"), TIMED_SIG)


class ReceiverTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.warnings = []
        handler = logcollector.make_handler(SECRET, self.dir, warn=self.warnings.append)
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        shutil.rmtree(self.dir)

    def post(self, path, body=b"", headers=None, conn=None):
        c = conn or http.client.HTTPConnection("127.0.0.1", self.server.server_address[1], timeout=5)
        c.request("POST", path, body=body, headers=headers or {})
        r = c.getresponse()
        r.read()
        if conn is None:
            c.close()
        return r

    def v2_headers(self, t, body=BODY):
        sig = hmac.new(SECRET.encode(), str(t).encode() + b"\n" + body, hashlib.sha256).hexdigest()
        return {"X-Player-Time": str(t), "X-Player-Sig": sig}

    def logged(self):
        out = ""
        for name in os.listdir(self.dir):
            with open(os.path.join(self.dir, name), encoding="utf-8") as f:
                out += f.read()
        return out

    def test_hello_returns_receiver_proof(self):
        r = self.post("/hello", headers={"X-Player-Nonce": NONCE})
        self.assertEqual(r.status, 200)
        self.assertEqual(r.getheader("X-Receiver-Proof"), PROOF)

    def test_hello_without_valid_nonce_is_rejected(self):
        self.assertEqual(self.post("/hello").status, 400)
        self.assertEqual(self.post("/hello", headers={"X-Player-Nonce": "xyz"}).status, 400)

    def test_hello_then_log_on_one_connection(self):
        c = http.client.HTTPConnection("127.0.0.1", self.server.server_address[1], timeout=5)
        self.assertEqual(self.post("/hello", headers={"X-Player-Nonce": NONCE}, conn=c).status, 200)
        self.assertEqual(self.post("/log", BODY, self.v2_headers(int(time.time())), conn=c).status, 200)
        c.close()
        self.assertIn("hallo", self.logged())

    def test_idle_connection_after_hello_is_closed(self):
        # Final review F4: an allowed client that keeps the connection open after /hello and never sends /log
        # must not hold a handler thread. The handler has a socket timeout (10 s, shortened here).
        handler = self.server.RequestHandlerClass
        self.assertTrue(0 < handler.timeout <= 30)
        handler.timeout = 0.3
        c = http.client.HTTPConnection("127.0.0.1", self.server.server_address[1], timeout=5)
        self.assertEqual(self.post("/hello", headers={"X-Player-Nonce": NONCE}, conn=c).status, 200)
        started = time.monotonic()
        self.assertEqual(c.sock.recv(1), b"")  # the server closed its end
        self.assertLess(time.monotonic() - started, 3)
        c.close()

    def test_v2_with_current_time_is_accepted(self):
        self.assertEqual(self.post("/log", BODY, self.v2_headers(int(time.time()))).status, 200)
        self.assertIn("hallo", self.logged())
        self.assertEqual(self.warnings, [])

    def test_v2_with_old_time_is_rejected(self):
        self.assertEqual(self.post("/log", BODY, self.v2_headers(int(time.time()) - 301)).status, 401)
        self.assertEqual(self.post("/log", BODY, self.v2_headers(int(time.time()) + 301)).status, 401)
        self.assertEqual(self.logged(), "")

    def test_v2_replay_is_rejected(self):
        h = self.v2_headers(int(time.time()))
        self.assertEqual(self.post("/log", BODY, h).status, 200)
        self.assertEqual(self.post("/log", BODY, h).status, 401)
        self.assertEqual(self.logged().count("hallo"), 1)

    def test_v2_signature_covers_the_time(self):
        h = self.v2_headers(int(time.time()))
        h["X-Player-Time"] = str(int(h["X-Player-Time"]) - 1)
        self.assertEqual(self.post("/log", BODY, h).status, 401)
        h["X-Player-Time"] = "jetzt"
        self.assertEqual(self.post("/log", BODY, h).status, 401)

    def test_v1_is_accepted_and_noted_once(self):
        for _ in range(2):
            sig = hmac.new(SECRET.encode(), BODY, hashlib.sha256).hexdigest()
            self.assertEqual(self.post("/log", BODY, {"X-Player-Sig": sig}).status, 200)
        self.assertEqual(self.logged().count("hallo"), 2)
        self.assertEqual(len(self.warnings), 1)
        self.assertIn("v1-Sender", self.warnings[0])

    def test_v1_with_wrong_signature_is_rejected(self):
        self.assertEqual(self.post("/log", BODY, {"X-Player-Sig": "00" * 32}).status, 401)


class RetentionTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.dir)

    def touch(self, name, age_days):
        path = os.path.join(self.dir, name)
        with open(path, "w") as f:
            f.write("x\n")
        t = time.time() - age_days * 86400
        os.utime(path, (t, t))
        return path

    def test_file_15_days_old_is_deleted(self):
        old = self.touch("player-2026-01-01.log", 15)
        recent = self.touch("player-2026-01-10.log", 13)
        other = self.touch("notes.txt", 30)
        self.assertEqual(logcollector.prune_logs(self.dir), [old])
        self.assertFalse(os.path.exists(old))
        self.assertTrue(os.path.exists(recent))
        self.assertTrue(os.path.exists(other))


class AllowlistTests(unittest.TestCase):
    """PLAYERLOG_ALLOW: only the listed source addresses may talk to the receiver (against a relaying impostor)."""

    def start(self, allow):
        self.dir = tempfile.mkdtemp()
        self.warnings = []
        handler = logcollector.make_handler(SECRET, self.dir, warn=self.warnings.append, allow=allow)
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def tearDown(self):
        if hasattr(self, "server"):
            self.server.shutdown()
            self.server.server_close()
            shutil.rmtree(self.dir)

    def post(self, path, body=b"", headers=None):
        c = http.client.HTTPConnection("127.0.0.1", self.server.server_address[1], timeout=5)
        c.request("POST", path, body=body, headers=headers or {})
        r = c.getresponse()
        r.read()
        c.close()
        return r

    def log_headers(self):
        t = int(time.time())
        sig = hmac.new(SECRET.encode(), str(t).encode() + b"\n" + BODY, hashlib.sha256).hexdigest()
        return {"X-Player-Time": str(t), "X-Player-Sig": sig}

    def test_allowed_address_is_served(self):
        self.start(logcollector.parse_allow("192.0.2.7, 127.0.0.1"))
        self.assertEqual(self.post("/hello", headers={"X-Player-Nonce": NONCE}).status, 200)
        self.assertEqual(self.post("/log", BODY, self.log_headers()).status, 200)
        self.assertEqual(self.warnings, [])

    def test_other_address_is_refused_and_noted_once(self):
        self.start(logcollector.parse_allow("192.0.2.7"))
        r = self.post("/hello", headers={"X-Player-Nonce": NONCE})
        self.assertEqual(r.status, 403)
        self.assertIsNone(r.getheader("X-Receiver-Proof"))
        self.assertEqual(self.post("/log", BODY, self.log_headers()).status, 403)
        self.assertEqual(os.listdir(self.dir), [])
        self.assertEqual(len(self.warnings), 1)
        self.assertIn("127.0.0.1", self.warnings[0])

    def test_unset_allows_everyone(self):
        self.start(logcollector.parse_allow(""))
        self.assertEqual(self.post("/hello", headers={"X-Player-Nonce": NONCE}).status, 200)

    def test_parse_allow(self):
        self.assertIsNone(logcollector.parse_allow(None))
        self.assertIsNone(logcollector.parse_allow(" , "))
        self.assertEqual(logcollector.parse_allow("192.0.2.7,::ffff:192.0.2.8"), {"192.0.2.7", "192.0.2.8"})
        with self.assertRaises(ValueError):
            logcollector.parse_allow("192.0.2.7,example.invalid")


if __name__ == "__main__":
    unittest.main()
