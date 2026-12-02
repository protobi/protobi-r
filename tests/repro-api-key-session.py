"""Run from the checkout with python3 tests/repro-api-key-session.py.

This standalone regression uses the real R client and two loopback HTTP origins.
It exits with status 1 when a write fails and 0 when all writes succeed.
Pass an alternative R command as arguments if Rscript is not on PATH.
"""

from contextlib import ExitStack
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
from threading import Thread
from urllib.parse import urlsplit


class ProtobiFixture(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/session":
            self.reply(200, {"session": self.has_session()}, session=True)
        else:
            self.reply(404, {"error": "Unknown fixture route"})

    def do_PUT(self):
        path = urlsplit(self.path).path
        if path == "/api/v3/dataset/fixture/data/redirect/properties":
            self.send_response(307)
            self.send_header("Location", "/api/v3/dataset/fixture/data/process/properties")
            self.send_header("Set-Cookie", "sessionId=fixture-session; Path=/; HttpOnly")
            self.end_headers()
            return
        if path not in {
            "/api/v3/dataset/fixture/data/process/properties",
            "/api/v3/dataset/fixture/data/process/run",
        }:
            self.reply(404, {"error": "Unknown fixture route"})
        elif self.headers.get("x-api-key") != "fixture-key":
            self.reply(401, {"error": "Invalid API key"})
        elif self.has_session():
            self.reply(403, {"error": "CSRF_TOKEN_INVALID"})
        else:
            self.reply(200, {"complete": True}, session=True)

    def has_session(self):
        return "sessionId=fixture-session" in self.headers.get("Cookie", "")

    def reply(self, status, data, session=False):
        body = json.dumps(data).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        if session:
            self.send_header("Set-Cookie", "sessionId=fixture-session; Path=/; HttpOnly")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


R_CHECKS = """
source("R/protobi.R")
branded <- Sys.getenv("PROTOBI_FIXTURE_BRANDED")
default <- Sys.getenv("PROTOBI_FIXTURE_DEFAULT")

update_properties <- function(host, process = "process") {
  result <- protobi_put_properties("fixture", "fixture-key", process, list(input = "file.csv"), host)
  stopifnot(length(result) == 1L, httr::status_code(result[[1L]]) == 200L)
}

run_process <- function(host) {
  result <- protobi_run_process("fixture", "process", "fixture-key", host, timeout_seconds = 1)
  stopifnot(identical(result, list(complete = TRUE)))
}

check <- function(label, operation) {
  result <- tryCatch(suppressMessages(operation()), error = identity)
  if (inherits(result, "error")) {
    message(label, " failed: ", conditionMessage(result))
    return(FALSE)
  }
  message(label, " succeeded")
  TRUE
}

passed <- c(
  check("First branded-host property update", function() update_properties(branded)),
  check("Second branded-host property update", function() update_properties(branded)),
  check("First default-host property update", function() update_properties(default)),
  check("Run process on branded host", function() run_process(branded)),
  check("Run process on default host", function() run_process(default)),
  check("Property update across a redirect that sets a cookie", function() {
    update_properties(default, "redirect")
  }),
  check("Shared session remains independent of API-key calls", function() {
    session_url <- paste0(branded, "/session")
    stopifnot(identical(protobi_get_url(session_url), list(session = FALSE)))
    update_properties(branded)
    stopifnot(identical(protobi_get_url(session_url), list(session = TRUE)))
  })
)
quit(status = if (all(passed)) 0L else 1L)
"""


def start_origin(stack):
    server = stack.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), ProtobiFixture))
    Thread(target=server.serve_forever, daemon=True).start()
    stack.callback(server.shutdown)
    return f"http://127.0.0.1:{server.server_port}"


def main():
    with ExitStack() as stack:
        env = dict(os.environ, NO_PROXY="127.0.0.1", no_proxy="127.0.0.1")
        env["PROTOBI_FIXTURE_BRANDED"] = start_origin(stack)
        env["PROTOBI_FIXTURE_DEFAULT"] = start_origin(stack)
        command = sys.argv[1:] or ["Rscript", "--vanilla", "-"]
        return subprocess.run(
            command, cwd=Path(__file__).resolve().parents[1], env=env,
            input=R_CHECKS, text=True, timeout=30,
        ).returncode


if __name__ == "__main__":
    sys.exit(main())
