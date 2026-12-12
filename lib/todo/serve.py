#!/usr/bin/env python3
"""serve.py: the to-do list as a page on 127.0.0.1.

  serve.py [--port N]    default $TODO_PORT or 7341; 0 takes any free port
"""

import errno
import http.server
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
TODO_PY = os.path.join(HERE, "todo.py")
PAGE = os.path.join(HERE, "page.html")
# The page fetches only from here, and no other site may frame it to steer a click.
PAGE_POLICY = ("default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
               "connect-src 'self'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")


TIMEOUT = 10


class Refused(Exception):
    """todo.py said no; the message is its one line."""

    def __init__(self, message, status=409):
        super().__init__(message)
        self.status = status


class Busy(Exception):
    """todo.py did not answer in time, as when it waits on a lock."""


def todo(*args):
    try:
        done = subprocess.run([sys.executable, TODO_PY, *args], capture_output=True, text=True, timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        raise Busy(f"todo.py did not answer in {TIMEOUT}s")
    if done.returncode != 0:
        # A refusal is one "todo: " line. Anything else is a crash, whose traceback stays
        # off the page.
        line = done.stderr.strip()
        if "\n" in line or not line.startswith("todo: "):
            raise Refused("todo.py stopped with an error; run it in a terminal to see why", 500)
        raise Refused(line.removeprefix("todo: "))
    return done.stdout


class BadRequest(Exception):
    """The request's body is not one a write takes."""


def tick(body):
    if not isinstance(body.get("undo", False), bool):
        raise BadRequest('send "undo" as true or false')
    todo("tick", body["id"], *(["--undo"] if body.get("undo") else []))


def choose(body):
    flags = [arg for key in ("next", "reason") if body.get(key) for arg in (f"--{key}", str(body[key]))]
    todo("choose", body["id"], body["move"], *flags)


def meeting(body):
    todo("meeting", body["id"], body["status"])


# path: (the string keys its body needs, the write)
WRITES = {"/api/tick": (("id",), tick), "/api/choose": (("id", "move"), choose),
          "/api/meeting": (("id", "status"), meeting)}


class Handler(http.server.BaseHTTPRequestHandler):
    def version_string(self):
        return "todo"

    def foreign(self):
        """Refuse a request that names another host: a page on some other site can point
        its own name at 127.0.0.1 and read or write as if it were this page."""
        port = self.server.server_address[1]
        if (self.headers.get("Host") or "").lower() in (f"127.0.0.1:{port}", f"localhost:{port}"):
            return False
        self.send_json(403, {"error": "this server answers only to 127.0.0.1"})
        return True

    def do_GET(self):
        if self.foreign():
            return
        if self.path == "/":
            with open(PAGE, "rb") as f:
                self.send(200, "text/html; charset=utf-8", f.read(), {"Content-Security-Policy": PAGE_POLICY})
        elif self.path == "/api/show":
            self.send_show()
        elif self.path in WRITES:
            self.send_json(405, {"error": f"{self.path} takes POST"})
        else:
            self.send_json(404, {"error": f"no route GET {self.path}"})

    def do_POST(self):
        if self.foreign():
            return
        if self.path not in WRITES:
            return self.send_json(404, {"error": f"no route POST {self.path}"})
        # JSON is not a type a cross-site form or a no-preflight fetch can send.
        if self.headers.get("Content-Type", "").split(";")[0].strip() != "application/json":
            return self.send_json(415, {"error": "send application/json"})
        keys, write = WRITES[self.path]
        body = self.read_body(*keys)
        if body is None:
            return
        try:
            write(body)
        except BadRequest as e:
            return self.send_json(400, {"error": str(e)})
        except Refused as e:
            return self.send_json(e.status, {"error": str(e)})
        except Busy as e:
            return self.send_json(503, {"error": str(e)})
        self.send_show()

    def send_show(self):
        try:
            view = json.loads(todo("show"))
        except Refused as e:
            return self.send_json(500, {"error": str(e)})
        except Busy as e:
            return self.send_json(503, {"error": str(e)})
        self.send_json(200, view)

    def log_message(self, format, *args):
        pass

    def read_body(self, *keys):
        """The request's JSON object, or None after a 400 when it lacks a string key."""
        length = self.headers.get("Content-Length") or "0"
        if not (length.isascii() and length.isdigit()):
            self.send_json(400, {"error": "send a Content-Length of 0 or more"})
            return None
        try:
            data = json.loads(self.rfile.read(int(length)))
        except ValueError:
            data = None
        if isinstance(data, dict) and any("\0" in v for v in data.values() if isinstance(v, str)):
            self.send_json(400, {"error": "send text with no NUL character"})
            return None
        if isinstance(data, dict) and all(isinstance(data.get(k), str) for k in keys):
            return data
        names = " and ".join(f'"{k}"' for k in keys)
        self.send_json(400, {"error": f"send a JSON object with a string {names}"})
        return None

    def send_json(self, status, payload):
        self.send(status, "application/json", json.dumps(payload).encode())

    def send(self, status, content_type, body, headers=None):
        self.send_response(status)
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)


def main(argv):
    port = int(os.environ.get("TODO_PORT") or 7341)
    if argv[:1] == ["--port"] and len(argv) == 2:
        port = int(argv[1])
    try:
        server = http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler)
    except OSError as e:
        if e.errno != errno.EADDRINUSE:
            raise
        print(f"todo: port {port} is taken; set TODO_PORT or pass --port", file=sys.stderr)
        return 1
    print(f"todo: serving http://127.0.0.1:{server.server_address[1]}/", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
