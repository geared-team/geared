import fcntl
import hashlib
import json
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

case = sys.argv[1]
base = Path.cwd()
root = Path(tempfile.mkdtemp(dir=base))
home = root / ".geared"
home.mkdir()
env = {
    "HOME": str(root),
    "GEARED_HOME": str(home),
    "PATH": str(root),
    "TMPDIR": str(root),
    "XDG_CONFIG_HOME": str(root),
    "CLAUDE_CONFIG_DIR": str(root / "claude"),
    "CODEX_HOME": str(root / "codex"),
    "DYLD_INSERT_LIBRARIES": str(base / "host.dylib"),
}
exe = base / "target/release/geared"
times, seen, accepted = [], {}, set()


class Stub(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        assert self.path == "/v1/hooks/batch"
        size = int(self.headers["Content-Length"])
        events = json.loads(self.rfile.read(size))["events"]
        ids = [event["id"] for event in events]
        for event in events:
            h = event["headers"]
            assert h["x-geared-hostname"] == "synthetic"
            body = json.dumps(event["body"], sort_keys=True).encode()
            key = (h["x-geared-time"], hashlib.sha256(body).digest())
            assert seen.setdefault(event["id"], key) == key
        now = time.monotonic()
        gap = now - times[-1] if times else 0
        times.append(now)
        n = len(times)
        code, yes, no = 200, ids, []
        if case in ("429", "503") and n <= 2:
            code = int(case)
        if case == "restart" and n == 1:
            code = 429
        if case == "plain" and n <= 3:
            code = 503
        if (case == "split" and len(ids) > 2) or (case == "size" and size > 1000000):
            code = 413
        if case == "partial" and n == 1:
            yes, no = ids[:1], ids[1:2]
        if code == 200:
            accepted.update(yes)
        print(n, len(ids), size, h["x-geared-queue-pending"], round(gap, 3))
        if n == 1 and case in ("lost", "timeout"):
            if case == "timeout":
                time.sleep(11)
            return
        out = json.dumps(
            {"accepted": yes, "rejected": no} if code == 200 else {}
        ).encode()
        self.send_response(code)
        if code in (429, 503) and case != "plain":
            self.send_header("Retry-After", "2")
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)


server = HTTPServer(("127.0.0.1", 0), Stub, bind_and_activate=False)
server.server_bind()
url = f"http://127.0.0.1:{server.server_port}"
(home / "config.json").write_text(json.dumps({"server": url}))


def listen():
    server.server_activate()
    threading.Thread(target=server.serve_forever, daemon=True).start()


def cli(*args, data=b""):
    p = subprocess.run(
        [exe, *args], cwd=root, env=env, input=data, stdout=subprocess.PIPE, check=False
    )
    if p.stdout:
        print(p.returncode, p.stdout.decode().strip())
    return p


def hook(i, length=0):
    raw = json.dumps(
        {"hook_event_name": "UserPromptSubmit", "session_id": str(i), "prompt": "test"},
        separators=(",", ":"),
    ).encode()
    prefix = b'"session_id":"'
    raw = raw.replace(prefix, prefix + b"x" * (length - len(raw)))
    assert cli("hook", "--agent", "codex", "--server", url, data=raw).returncode == 0


def wait_for(test):
    end = time.monotonic() + 90
    while not test():
        assert time.monotonic() < end
        time.sleep(0.01)


if case != "down":
    listen()
lock = (home / "worker.lock").open("a")
fcntl.flock(lock, fcntl.LOCK_EX)
cli("status", "--json")
counts = {"cap": 10001, "split": 8, "partial": 3, "down": 105, "429": 101, "503": 101}
sizes = {
    "input": [4194303, 4194304, 4194305],
    "size": [400000, 400000, 400000, 1200000, 100],
}
for i, length in enumerate(sizes.get(case, [0] * counts.get(case, 4))):
    hook(i, length)
    if case == "input":
        cli("status", "--json")
db = sqlite3.connect(home / "events.db", isolation_level=None)
if case == "write":
    db.execute("BEGIN IMMEDIATE")
    hook(4)
    db.rollback()
    cli("status", "--json")
    hook(5)
cli("status", "--json")
original = {r[0] for r in db.execute("SELECT id FROM events")}
time.sleep(0.2)
assert not times
lock.close()
if case == "resume":
    hook(4)
    wait_for(lambda: not db.execute("SELECT 1 FROM events").fetchone())
else:
    worker = subprocess.Popen([exe, "sync", "--json"], cwd=root, env=env)
    if case in ("429", "503", "restart", "down", "lost", "timeout"):
        for attempt in range(1, 4 if case == "down" else 2):
            wait_for(
                lambda attempt=attempt: (
                    (db.execute("SELECT max(attempts) FROM events").fetchone()[0] or 0)
                    >= attempt
                )
            )
            cli("status", "--json")
    if case == "down":
        listen()
    if case in ("429", "503"):
        hook(101)
        cli("status", "--json")
    if case == "restart":
        worker.terminate()
    print("sync exit", worker.wait(timeout=90))
cli("status", "--json")
if case in ("size", "partial"):
    cli("sync", "--json")
    cli("retry", "--dry-run", "--json")
    case = "manual"
if case in ("manual", "restart"):
    cli("retry", "--json")
    cli("status", "--json")
print(len(original), len(times), len(seen), len(accepted))
assert original <= seen.keys() == accepted
assert not db.execute("SELECT 1 FROM events").fetchone()
