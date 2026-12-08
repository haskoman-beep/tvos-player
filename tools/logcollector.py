#!/usr/bin/env python3
"""Receives log lines from the Player app on the local network and writes them to logs/player-YYYY-MM-DD.log.
Announces itself via Bonjour (_playerlog._tcp, service name "Player-Log"), so the app finds it without an IP address;
choose that name once on the TV (Einstellungen > System > Fern-Log).

Every /log request must carry X-Player-Sig: hex HMAC-SHA256 with the shared secret. The same secret goes into the phone page
of the app (System > "Fern-Log: gemeinsames Geheimnis").

Protocol v2: before sending, the app posts /hello with X-Player-Nonce (32 hex); the receiver proves it knows the secret
with X-Receiver-Proof = HMAC(secret, "receiver:" + nonce). The app then posts /log on the same connection with
X-Player-Time (unix seconds) and X-Player-Sig = HMAC(secret, time + "\n" + body). Times more than 300 s off and a
(time, signature) pair already seen in the last 10 minutes are rejected (401).
Protocol v1 (X-Player-Sig = HMAC(secret, body), no time) is still accepted, noted once per run ("v1-Sender").
Log files older than 14 days are deleted at start and once a day. The secret is read from the environment
variable PLAYERLOG_SECRET or from a file given with --secret-file PATH; it is never stored in this script.

Environment: PLAYERLOG_PORT (8770), PLAYERLOG_DIR (../../logs), PLAYERLOG_BIND (0.0.0.0), PLAYERLOG_NAME (Player-Log).
PLAYERLOG_ALLOW: comma-separated source IP addresses (the TV's) that may use /hello and /log; any other address gets
403 before any proof or signature work, noted once per address and run. Set it at deploy time, never in the repo. It
stops a device that squats the Bonjour name from relaying the app's /hello to this receiver to pass the proof. Unset:
every address is served (the startup line says so).
Announcing uses avahi-publish (Linux) or, where that is missing, dns-sd (macOS). --no-announce skips it (local tests)."""
import argparse, datetime, glob, hashlib, hmac, ipaddress, json, os, re, shutil, signal, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAX_BODY = 4 * 1024 * 1024
SIG_HEADER = "X-Player-Sig"
TIME_HEADER = "X-Player-Time"
NONCE_HEADER = "X-Player-Nonce"
PROOF_HEADER = "X-Receiver-Proof"
NONCE = re.compile("[0-9a-fA-F]{32}")
MAX_SKEW = 300          # seconds a v2 timestamp may be off
REPLAY_WINDOW = 600     # seconds a seen (time, signature) pair is remembered
RETENTION_DAYS = 14
CONTROL = re.compile("[\x00-\x1f\x7f-\x9f]")


def clean(value):
    """One log field as a single printable line: control characters (newlines, ESC sequences) become U+FFFD."""
    return CONTROL.sub("�", str(value))


def load_secret(path):
    if path:
        with open(path, encoding="utf-8") as f:
            return f.read().strip()
    return os.environ.get("PLAYERLOG_SECRET", "").strip()


def receiver_proof(key, nonce):
    return hmac.new(key, ("receiver:" + nonce).encode("ascii"), hashlib.sha256).hexdigest()


def timed_signature(key, t, body):
    return hmac.new(key, str(t).encode("ascii") + b"\n" + body, hashlib.sha256).hexdigest()


def prune_logs(log_dir, now=None, days=RETENTION_DAYS):
    """Deletes player-*.log files last written more than `days` ago; returns the deleted paths."""
    cutoff = (time.time() if now is None else now) - days * 86400
    removed = []
    for path in sorted(glob.glob(os.path.join(log_dir, "player-*.log"))):
        try:
            if os.path.getmtime(path) < cutoff:
                os.remove(path)
                removed.append(path)
        except OSError:
            pass
    return removed


class ReplayGuard:
    """(time, signature) pairs accepted in the last REPLAY_WINDOW seconds."""

    def __init__(self):
        self.lock = threading.Lock()
        self.seen = {}

    def first_use(self, entry, now):
        with self.lock:
            for k in [k for k, at in self.seen.items() if now - at > REPLAY_WINDOW]:
                del self.seen[k]
            if entry in self.seen:
                return False
            self.seen[entry] = now
            return True


def canonical_ip(text):
    """Normalised address text; IPv4-mapped IPv6 (::ffff:a.b.c.d) becomes plain IPv4. ValueError if not an IP."""
    ip = ipaddress.ip_address(text.strip())
    if ip.version == 6 and ip.ipv4_mapped:
        ip = ip.ipv4_mapped
    return str(ip)


def parse_allow(value):
    """PLAYERLOG_ALLOW as a set of addresses; None (allow everyone) when unset or empty."""
    items = [v for v in (value or "").split(",") if v.strip()]
    return {canonical_ip(v) for v in items} or None


def warn_stderr(text):
    print(text, file=sys.stderr, flush=True)


def make_handler(secret, log_dir, warn=warn_stderr, clock=time.time, allow=None):
    """`allow`: set of source addresses (parse_allow) or None for everyone."""
    key = secret.encode("utf-8")
    refused = set()
    refused_lock = threading.Lock()
    replay = ReplayGuard()
    v1_noted = threading.Event()

    class H(BaseHTTPRequestHandler):
        timeout = 10  # seconds per socket operation; idle connections do not hold a thread forever
        protocol_version = "HTTP/1.1"  # /hello keeps the connection open for the /log that follows

        def reply(self, status, headers=(), keep_open=False):
            self.send_response(status)
            for name, value in headers:
                self.send_header(name, value)
            self.send_header("Content-Length", "0")
            if not keep_open:
                self.send_header("Connection", "close")
            self.end_headers()

        def hello(self):
            if self.headers.get("Content-Length", "0") != "0":
                return self.reply(400)
            nonce = (self.headers.get(NONCE_HEADER) or "").strip()
            if not NONCE.fullmatch(nonce):
                return self.reply(400)
            self.reply(200, [(PROOF_HEADER, receiver_proof(key, nonce))], keep_open=True)

        def signed(self, body):
            # Header values arrive as latin-1 text; compare bytes, compare_digest refuses non-ASCII str (TypeError).
            got = (self.headers.get(SIG_HEADER) or "").strip().lower().encode("latin-1", "replace")
            stamp = self.headers.get(TIME_HEADER)
            if stamp is None:
                want = hmac.new(key, body, hashlib.sha256).hexdigest().encode("ascii")
                if not hmac.compare_digest(want, got):
                    return False
                if not v1_noted.is_set():
                    v1_noted.set()
                    warn("logcollector: v1-Sender (signature without timestamp) accepted; "
                         "update the app to protocol v2")
                return True
            stamp = stamp.strip()
            if not (stamp.isascii() and stamp.isdigit()) or len(stamp) > 12:
                return False
            t = int(stamp)
            now = clock()
            if abs(now - t) > MAX_SKEW:
                return False
            want = timed_signature(key, t, body).encode("ascii")
            if not hmac.compare_digest(want, got):
                return False
            return replay.first_use((t, want), now)

        def allowed(self):
            if allow is None:
                return True
            try:
                source = canonical_ip(self.client_address[0])
            except ValueError:
                source = str(self.client_address[0])
            if source in allow:
                return True
            with refused_lock:
                first = source not in refused
                refused.add(source)
            if first:
                warn(f"logcollector: refused {source} (not in PLAYERLOG_ALLOW); further requests from it not noted")
            return False

        def do_POST(self):
            if not self.allowed():
                return self.reply(403)
            if self.path == "/hello":
                return self.hello()
            if self.path != "/log":
                return self.reply(404)
            try:
                n = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                return self.reply(400)
            if n < 0:
                return self.reply(400)
            if n > MAX_BODY:
                return self.reply(413)
            body = self.rfile.read(n)
            if len(body) != n:
                return self.reply(400)
            if not self.signed(body):
                return self.reply(401)
            try:
                lines = json.loads(body)
            except ValueError:
                return self.reply(400)
            if not isinstance(lines, list):
                return self.reply(400)
            out = []
            for e in lines:
                if not isinstance(e, dict):
                    continue
                level = clean(e.get("l", "info")).upper()
                out.append(f"{clean(e.get('t', ''))} [{clean(e.get('s', ''))}] {level:5} "
                           f"{clean(e.get('c', ''))}: {clean(e.get('m', ''))}\n")
            day = datetime.date.today().isoformat()
            with open(os.path.join(log_dir, f"player-{day}.log"), "a", encoding="utf-8") as f:
                f.writelines(out)
            self.reply(200)

        def do_GET(self):
            self.reply(404)

        def log_message(self, *a):
            pass

    return H


def prune_daily(log_dir):
    """Deletes old log files now and then every 24 hours (daemon thread)."""
    def run():
        while True:
            for path in prune_logs(log_dir):
                warn_stderr(f"logcollector: deleted {os.path.basename(path)} (older than {RETENTION_DAYS} days)")
            time.sleep(86400)
    threading.Thread(target=run, name="prune", daemon=True).start()


def announce_command(name, port, which=shutil.which):
    """Bonjour announcement: avahi-publish on Linux, dns-sd on macOS; None when neither exists."""
    if which("avahi-publish"):
        return ["avahi-publish", "-s", name, "_playerlog._tcp", str(port)]
    if which("dns-sd"):
        return ["dns-sd", "-R", name, "_playerlog._tcp", "local", str(port)]
    return None


def main():
    ap = argparse.ArgumentParser(description="Player log receiver (signed requests only).")
    ap.add_argument("--secret-file", help="file with the shared secret (default: env PLAYERLOG_SECRET)")
    ap.add_argument("--no-announce", action="store_true", help="do not announce via avahi-publish")
    args = ap.parse_args()

    secret = load_secret(args.secret_file)
    if not secret:
        sys.exit("logcollector: no shared secret. Set PLAYERLOG_SECRET or pass --secret-file PATH "
                 "(the same value as on the app's phone page).")
    port = int(os.environ.get("PLAYERLOG_PORT", "8770"))
    bind = os.environ.get("PLAYERLOG_BIND", "0.0.0.0")
    name = os.environ.get("PLAYERLOG_NAME", "Player-Log")
    try:
        allow = parse_allow(os.environ.get("PLAYERLOG_ALLOW"))
    except ValueError as e:
        sys.exit(f"logcollector: PLAYERLOG_ALLOW holds something that is not an IP address ({e})")
    if allow is None:
        warn_stderr("logcollector: source allowlist off (PLAYERLOG_ALLOW unset), every address is served")
    else:
        warn_stderr(f"logcollector: source allowlist on, {len(allow)} address(es)")
    log_dir = os.environ.get("PLAYERLOG_DIR",
                             os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "logs"))
    os.makedirs(log_dir, exist_ok=True)
    prune_daily(log_dir)

    pub = None
    if not args.no_announce:
        cmd = announce_command(name, port)
        if cmd:
            pub = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        else:
            print("logcollector: neither avahi-publish nor dns-sd found, not announcing via Bonjour", file=sys.stderr)

    def stop(*_):
        if pub:
            pub.terminate()
        sys.exit(0)

    signal.signal(signal.SIGTERM, stop)
    try:
        ThreadingHTTPServer((bind, port), make_handler(secret, log_dir, allow=allow)).serve_forever()
    finally:
        if pub:
            pub.terminate()


if __name__ == "__main__":
    main()
