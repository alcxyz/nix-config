#!/usr/bin/env python3
"""Contract test for the gt in modules/home-manager/programs/tea: it answers
T3 Code's calls with the token file and keeps the token out of its output.

Usage: test-gt-wrapper.py (needs bash, curl and jq)
"""
import http.server
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest

BODY = Path(__file__).parents[2] / "modules/home-manager/programs/tea/gt-with-token-file.sh"
TOKEN = "test-token-value"


class Forge(http.server.BaseHTTPRequestHandler):
    requests = []

    def answer(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
        self.requests.append((self.command, self.path, self.headers["Authorization"], body))
        status, headers, text = {
            "/api/v1/user": (200, {}, '{"login": "someone"}'),
            "/api/v1/repos/o/old": (301, {"Location": "/api/v1/user"}, ""),
            "/api/v1/repos/o/r/pulls": (201 if body else 200, {"Link": '<u>; rel="next"', "X-Total-Count": "70"}, body or "[]"),
        }.get(self.path, (404, {}, '{"message": "not found"}'))
        self.send_response(status)
        for name, value in {**headers, "Content-Length": str(len(text.encode()))}.items():
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(text.encode())

    do_GET = do_POST = do_PATCH = answer

    def log_message(self, *arguments):
        pass


class GtTests(unittest.TestCase):
    def setUp(self):
        Forge.requests.clear()
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Forge)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name)
        self.token = self.directory / "token"
        self.token.write_text(TOKEN + "\n")

    def gt(self, *arguments, body=None, url=None, token=None):
        # Bindings and options as writeShellApplication and default.nix set them.
        script = self.directory / "gt"
        script.write_text(f"set -euo pipefail\ntea_url={url or self.url}\ntea_ssh_host=ssh.example\n" + BODY.read_text())
        environment = {k: v for k, v in os.environ.items() if k != "FORGEJO_API_TOKEN_FILE" and "proxy" not in k.lower()}
        if token != "":
            environment["FORGEJO_API_TOKEN_FILE"] = str(token or self.token)
        # Curl would trace the token to its output with this.
        (self.directory / ".curlrc").write_text('trace-ascii = "-"\ntrace-config = all\n')
        environment["HOME"] = environment["CURL_HOME"] = str(self.directory)
        result = subprocess.run(["bash", script, *arguments], input=body or "", env=environment, text=True, capture_output=True, timeout=30)
        self.assertNotIn(TOKEN, result.stdout + result.stderr)
        return result.returncode, result.stdout, result.stderr

    def api(self, path, *arguments, **options):
        return self.gt("api", "--include", "--host", self.url, *arguments, f"{self.url}/api/v1/{path}", **options)

    def test_accounts(self):
        status, output, _ = self.gt("auth", "status", "--json", "host,user,active")
        self.assertEqual((status, json.loads(output)), (0, [{"host": self.url, "user": "", "active": True}]))
        self.assertEqual(Forge.requests, [])
        verify = ("auth", "status", "--verify", "--json", "host,user,active,verified,error")
        status, output, _ = self.gt(*verify)
        self.assertEqual((status, json.loads(output)), (0, [{"host": self.url, "user": "someone", "active": True, "verified": True}]))
        status, output, _ = self.gt(*verify, url=self.url + "/elsewhere")
        self.assertEqual((status, json.loads(output)[0]["error"]), (0, "the server refused the token"))
        status, output, _ = self.gt(*verify, url="http://127.0.0.1:1")
        self.assertEqual((status, json.loads(output)[0]["error"]), (0, "cannot reach the server"))
        self.assertEqual(self.gt("auth", "status", "--json", "host", token="")[:2], (0, "[]\n"))

    def test_settings(self):
        self.assertEqual(self.gt("version")[0], 0)
        self.assertEqual(self.gt("config", "get", "ssh_host", "--host", self.url)[:2], (0, "ssh.example\n"))
        self.assertEqual(self.gt("config", "get", "default_host")[:2], (0, self.url + "\n"))

    def test_requests(self):
        status, output, headers = self.api("repos/o/r/pulls", "--method", "GET")
        self.assertEqual((status, output, headers), (0, "[]", 'HTTP/1.1 200\nlink: <u>; rel="next"\nx-total-count: 70\n'))
        status, output, headers = self.api("repos/o/r/pulls", "--method", "POST", "--input", "-", body='{"title": "é"}')
        self.assertEqual((status, output), (0, '{"title": "é"}'))
        self.assertTrue(headers.startswith("HTTP/1.1 201\n"))
        # A renamed repository, and no empty header lines, which T3 would misread.
        self.assertEqual(self.api("repos/o/old"), (0, '{"login": "someone"}', "HTTP/1.1 200\n"))
        self.assertEqual({request[2] for request in Forge.requests}, {"token " + TOKEN})
        status, output, headers = self.api("repos/o/missing")
        self.assertEqual((status, output, headers), (1, '{"message": "not found"}', "HTTP/1.1 404\n"))

    def test_refusals(self):
        self.assertEqual(self.api("user", token="")[0], 4)
        self.assertEqual(self.gt("api", "--include", "https://other.example/api/v1/user")[0], 2)
        self.assertEqual(self.gt("pulls")[0], 2)
        self.assertEqual(self.api("user", "--user", "someone")[0], 2)
        other = ("--host", "https://other.example")
        self.assertEqual(self.gt("config", "get", "ssh_host", *other)[:2], (1, ""))
        self.assertEqual(self.gt("api", *other, f"{self.url}/api/v1/user")[:2], (1, ""))
        empty = self.directory / "empty"
        empty.write_text(" \n")
        for token in (empty, self.directory / "missing"):
            status, output, error = self.gt("auth", "status", "--json", "host", token=token)
            self.assertEqual((status, output), (1, ""))
            self.assertIn(f"no token in {token}", error)
        self.assertEqual(Forge.requests, [])

    def test_socket_output(self):
        """Node gives its children sockets, which cannot be opened by path."""
        import socket
        ours, theirs = socket.socketpair()
        self.gt("version")
        with ours, theirs:
            environment = {**os.environ, "FORGEJO_API_TOKEN_FILE": str(self.token)}
            subprocess.run(["bash", self.directory / "gt", "api", f"{self.url}/api/v1/user"], env=environment,
                           stdin=theirs, stdout=theirs, stderr=theirs, check=True, timeout=30)
            self.assertIn('{"login": "someone"}', ours.recv(4096).decode())


if __name__ == "__main__":
    unittest.main()
