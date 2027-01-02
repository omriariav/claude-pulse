"""Drive actual polls one at a time. All daemon files and processes are test-owned."""
import http.server
import json
import os
from pathlib import Path
import select
import shutil
import ssl
import subprocess
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
FEED = "/warningMessages/alert/Alerts.json"
ALERT = b'\xef\xbb\xbf{"id":"42","cat":"1","title":"test","data":["Test City"]}\r\n'
UNKNOWN = "Home Front Command alert, check the app"
QUIET = b"\xef\xbb\xbf\r\n"


class Feed(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.server.paths.append(self.path)
        status, body, location = self.server.responses.pop(0)
        if status == "timeout":
            # Send a complete-looking alert but stall before the transfer ends.
            self.send_response(200)
            self.send_header("Content-Length", str(len(body) + 1))
            self.end_headers()
            self.wfile.write(body)
            # Longer than poll()'s watchdog, so removing curl's deadline fails.
            time.sleep(12)
            return
        if status == "slow":
            time.sleep(4)
            status = 200
        self.send_response(status)
        if location:
            self.send_header("Location", location)
        self.end_headers()
        self.wfile.write(body)


def executable(path, program):
    path.write_text("#!/bin/bash\n" + program)
    path.chmod(0o700)


def exercise(tmp, server):
    # Redirect every connection (even an erroneous cross-host redirect) to
    # loopback. Keep curl's real TLS, URL resolution and HTTP status handling.
    curl = shutil.which("curl")
    executable(tmp / "curl", f"""
echo "request" >> "$HOME/requests"
exec "{curl}" -q --noproxy '*' --connect-to ::127.0.0.1:{server.server_port} --cacert "$HOME/cert" "$@"
""")
    executable(tmp / "sleep", 'echo "$1"; read -r next\n')
    executable(tmp / "pgrep", 'exit 0\n')
    env = dict(HOME=str(tmp), PATH=str(tmp) + ":" + os.environ["PATH"],
               RED_ALERT_STATE_DIR=str(tmp), RED_ALERT_MODE="all", RED_ALERT_SOUND="off",
               CLAUDE_PULSE_TAB_TITLE="off", LC_ALL="C")
    health = tmp / "feed_status"
    state = tmp / "red_alert_state.json"
    requests = tmp / "requests"
    daemon = subprocess.Popen(["/bin/bash", ROOT / "red-alert-daemon.sh"], env=env,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def poll(status, body=b"", location=None, follow=False):
        server.paths = []
        server.responses = [(status, body, location)]
        if follow:
            server.responses.append((200, QUIET, None))
        if requests.exists():
            requests.write_text("")
            daemon.stdin.write("next\n")
            daemon.stdin.flush()
        assert select.select([daemon.stdout], [], [], 8)[0], "poll did not finish"
        wait = daemon.stdout.readline().strip()
        assert wait == "2", f"unexpected delay {wait} on {status}"
        assert server.paths == ([FEED, "/moved"] if follow else [FEED]), server.paths
        assert len(requests.read_text().splitlines()) == len(server.paths), "extra request"

    def render(density="regular", **extra):
        return subprocess.check_output(
            [ROOT / "claude-pulse"], env=dict(env, CLAUDE_PULSE_DENSITY=density, **extra),
            input='{"cwd":"/test","context_window":{"total_input_tokens":5000},"model":{"id":"claude-opus-4-6"}}', text=True, timeout=10)

    def stamp(age, mode="ok", pid=daemon.pid):
        health.write_text(f"{pid} {int(time.time()) - age} {mode}\n")

    try:
        poll(403, ALERT)
        assert not state.exists()
        assert "Checking alerts feed" in render()
        for code, body, location in [
                (403, ALERT, None), (500, b"{}", None), (204, b"", None),
                (200, b"{broken", None), (200, b"{} {}", None), (200, b"[null,42]", None), (200, b"<html>", None),
                (200, b'{"title":"Not Found"}', None), (200, b'[{"title":"Not Found","status":404,"data":[]}]', None),
                (200, b'{"id":"1","cat":null,"title":" ","data":[" "]}', None), (200, b'[{"id":"1"},{"cat":""}]', None),
                (302, b"", "https://www.oref.org.il.example.org/path"),
                (302, b"", "//example.org/path"), (302, b"", "http://www.oref.org.il/path"),
                (302, b"", "https://www.oref.org.il@example.org/path"),
                ("timeout", ALERT, None)]:
            stamp(60)
            before = health.read_bytes()
            poll(code, body, location)
            assert health.read_bytes() == before and not state.exists(), (code, body, location)
        print("PASS HTTP failures, malformed data, unsafe redirects, timeout and retry cadence")
        for density in ("minimal", "regular", "heavy", "taboola"):
            line = render(density)
            assert "Alerts feed stale" in line and "🟢" not in line, line
        health.unlink()
        assert "Alerts feed stale" in render()
        stamp(0, pid=1)
        assert "Alerts feed stale" in render()
        stamp(31, "checking")
        assert "Alerts feed stale" in render()
        stamp(0)
        (tmp / ".claude").mkdir()
        (tmp / ".claude/red-alert-daemon.sh").write_text("#!/bin/bash\n# test v99.99.99: fixture\n")
        assert "🟢" not in render("taboola")
        (tmp / ".claude/red-alert-daemon.sh").unlink()
        for location in ("/moved", "https://www.oref.org.il/moved"):
            stamp(60)
            poll(302, location=location, follow=True)
            assert "🟢" in render()
        for body in (b"", QUIET, b"\x00\r\n", b"{}", b"[]"):
            stamp(60)
            poll(200, body)
            assert "🟢" in render() and not state.exists(), body
        print("PASS startup, missing/foreign/stale state, all densities, redirects and quiet 200s")
        stamp(60)
        poll(500, ALERT)
        poll("slow", ALERT)
        assert "feed stale" not in render()
        assert json.loads(state.read_text())["alert_id"] == "42"
        stamp(60)
        line = render()
        assert "MISSILES" in line and "Alerts feed stale" in line, line
        poll(200, QUIET)
        assert "MISSILES" in render() and "feed stale" not in render()
        state.unlink()
        # The poll watchdog also catches quadratic whitespace removal on Bash 3.2.
        cities = [f"City number {i} - long regional name" for i in range(500)]
        poll(200, json.dumps(dict(cat=1, title="Large", id="many", data=cities)).encode())
        assert json.loads(state.read_text())["cities"] == cities
        print("PASS slow success within five seconds and 500-city alert")
        state.unlink()
        poll(200, json.dumps([None, dict(cat=4, data=[" Usable ", None, 7, {}, " "]),
                              dict(cat=5, data="Second"), dict(cat=13, data={})]).encode())
        line = render()
        snapshot = json.loads(state.read_text())
        rows = [snapshot] + snapshot["concurrent"]
        assert {row["cat"]: row["cities"] for row in rows} == {
            "4": ["Usable"], "5": ["Second"], "infiltration": []}
        for label in ("RADIOLOGICAL", "Usable", "TSUNAMI", "Second", "INFILTRATION"):
            assert label in line, line
        assert "🟢" not in line
        state.unlink()
        unknown = dict(cat=90, title="Warning 100%", data=["Test City"], id="43")
        poll(200, json.dumps(dict(unknown, title="האירוע הסתיים")).encode())
        assert not state.exists()
        poll(200, json.dumps(dict(unknown, data=[])).encode())
        assert f"ALERT · {UNKNOWN}" in render() and "🟢" not in render()
        poll(200, json.dumps(unknown).encode())
        assert f"ALERT · {UNKNOWN} · Test City" in render()
        log = (tmp / "red_alert_daemon.log").read_text()
        assert log.count("Unknown category: 90 title=Warning 100%") == 2
        assert "ALERT cat=90" not in log
        # An entry without a category number is a warning, alone or in a list.
        missile = dict(id="1", cat="1", title="Rockets", data=["Tel Aviv"])
        for number in ({}, dict(cat=None), dict(cat=" "), dict(cat=[])):
            lost = dict(number, id="2", title="Fixture notice", data=["Haifa"])
            for body in (lost, [missile, lost], [lost, missile]):
                state.unlink(missing_ok=True)
                stamp(60)
                log_file = tmp / "red_alert_daemon.log"
                seen = log_file.read_text().count("Unknown category: unknown title=Fixture notice")
                poll(200, json.dumps(body).encode())
                assert log_file.read_text().count("Unknown category: unknown title=Fixture notice") == seen + 1
                for density in ("minimal", "regular", "heavy", "taboola"):
                    line = render(density, RED_ALERT_MODE="", RED_ALERT_CITIES="Haifa")
                    assert f"ALERT · {UNKNOWN} · Haifa" in line and "MISSILES" not in line, line
                    assert "🟢" not in line and "stale" not in line, line
                line = render(RED_ALERT_MODE="", RED_ALERT_CITIES="Tel Aviv")
                assert "ALERT ·" not in line and ("MISSILES" in line) == (body is not lost), line
        # Different titles are different warnings, each with its own cities.
        state.unlink()
        poll(200, json.dumps([dict(title="First", data=["Haifa"]), dict(title="Second", data=["Eilat"]),
                              dict(title="No place"), dict(data=["Acre"])]).encode())
        for city, title in (("Haifa", f"{UNKNOWN} · Haifa"), ("Eilat", f"{UNKNOWN} · Eilat"), ("Acre", "ALERT · Acre")):
            line = render("minimal", RED_ALERT_MODE="", RED_ALERT_CITIES=city)
            assert title in line and "No place" not in line, line
        log = (tmp / "red_alert_daemon.log").read_text()
        assert log.count("Skipped entry without category or city: title=No place") == 1
        assert "Not Found" not in log
        # The feed repeats an entry for a while. Log each one once.
        for title in ("No place", "Other notice", "No place", "Other notice"):
            poll(200, json.dumps([dict(title=title), dict(data=["Acre"])]).encode())
        log = (tmp / "red_alert_daemon.log").read_text()
        for title in ("No place", "Other notice"):
            assert log.count(f"Skipped entry without category or city: title={title}") == 1, title
        # With a number, a warning without cities still reaches everyone.
        state.unlink()
        poll(200, json.dumps([dict(title="No place"), dict(cat=90, title="Everywhere")]).encode())
        line = render(RED_ALERT_MODE="", RED_ALERT_CITIES="Haifa")
        assert f"ALERT · {UNKNOWN}" in line and "No place" not in line, line
        # An ending without a number shows nothing and leaves the others alone.
        ended = dict(title="האירוע הסתיים", data=["Tel Aviv"])
        for body, label in ((ended, None), ([ended], None), ([missile, ended], "MISSILES")):
            state.unlink(missing_ok=True)
            stamp(60)
            poll(200, json.dumps(body).encode())
            line = render()
            assert "הסתיים" not in line and "stale" not in line, line
            assert state.exists() == bool(label) and (not label or label in line), line
        print("PASS entries without a category number, alone and in lists")
        state.unlink()
        health.unlink()
        health.mkdir()
        poll(200, ALERT)
        assert json.loads(state.read_text())["cat"] == "1"
        assert daemon.poll() is None and not list(tmp.glob("feed_status.*"))
        print("PASS BOM alert, recovery, unknown category, resolution and failed clock write")
    finally:
        daemon.terminate()
        daemon.stdin.close()
        daemon.wait(timeout=8)


with tempfile.TemporaryDirectory() as folder:
    directory = Path(folder)
    (directory / "tls.cnf").write_text("""[req]
distinguished_name = dn
x509_extensions = ext
[dn]
[ext]
subjectAltName = DNS:www.oref.org.il
basicConstraints = CA:TRUE
""")
    subprocess.run(["openssl", "req", "-x509", "-nodes", "-newkey", "rsa:2048",
                    "-days", "1", "-subj", "/CN=www.oref.org.il", "-config", "tls.cnf",
                    "-keyout", "key", "-out", "cert"], cwd=directory, check=True, stderr=subprocess.PIPE)
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Feed) as server:
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(directory / "cert", directory / "key")
        server.socket = tls.wrap_socket(server.socket, server_side=True)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            exercise(directory, server)
        finally:
            server.shutdown()
