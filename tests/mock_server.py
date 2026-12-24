#!/usr/bin/env python3
"""Mock HTTP and SMTP server that records what it receives.

Usage: mock_server.py DIR

Writes the chosen ports to DIR/http_port and DIR/smtp_port, and appends each
request to DIR/requests.jsonl. The HTTP reply is read per request from
DIR/reply_status and DIR/reply_body when those files exist.
"""
import json
import pathlib
import socketserver
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BASE = pathlib.Path(sys.argv[1])
LOCK = threading.Lock()


def record(entry):
    with LOCK, open(BASE / "requests.jsonl", "a", encoding="utf-8") as out:
        out.write(json.dumps(entry) + "\n")


def reply(name, default):
    path = BASE / name
    return path.read_text(encoding="utf-8").strip() if path.exists() else default


class Http(BaseHTTPRequestHandler):
    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        record({
            "path": self.path,
            "headers": {k.lower(): v for k, v in self.headers.items()},
            "json": json.loads(raw),
        })
        body = reply("reply_body", '{"code":"00"}').encode()
        self.send_response(int(reply("reply_status", "200")))
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class Smtp(socketserver.StreamRequestHandler):
    def say(self, line):
        self.wfile.write(line.encode() + b"\r\n")

    def handle(self):
        sender, recipients = "", []
        self.say("220 mock")
        for raw in self.rfile:
            line = raw.decode().strip()
            verb = line.upper()
            if verb.startswith("MAIL FROM:"):
                sender = line[10:]
            elif verb.startswith("RCPT TO:"):
                recipients.append(line[8:])
            elif verb == "DATA":
                self.say("354 go ahead")
                data = []
                for part in self.rfile:
                    if part == b".\r\n":
                        break
                    data.append(part.decode())
                record({"smtp_from": sender, "smtp_to": recipients, "data": "".join(data)})
            elif verb == "QUIT":
                self.say("221 bye")
                return
            self.say("250 ok")


def serve(name, server):
    threading.Thread(target=server.serve_forever, daemon=True).start()
    tmp = BASE / (name + ".tmp")
    tmp.write_text(str(server.server_address[1]))
    tmp.rename(BASE / name)


serve("smtp_port", socketserver.ThreadingTCPServer(("localhost", 0), Smtp))
serve("http_port", ThreadingHTTPServer(("localhost", 0), Http))
threading.Event().wait()
