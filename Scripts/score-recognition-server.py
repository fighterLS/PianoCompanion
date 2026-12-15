#!/usr/bin/env python3
"""Run the existing MusicXML conversion script from a Mac on the local network."""

import argparse
import base64
import binascii
import hmac
import json
import os
from pathlib import Path
import secrets
import signal
import socket
import subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from tempfile import TemporaryDirectory
from threading import Lock


MAX_BODY = 32_000_000
MAX_PAGES = 6
MAX_XML = 5_000_000
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
CONVERTER = Path(__file__).resolve().with_name("image-to-musicxml.swift")


class RecognitionHandler(BaseHTTPRequestHandler):
    def setup(self):
        super().setup()
        self.connection.settimeout(15)

    def do_POST(self):
        if self.path != "/recognize":
            self.reply(404)
            return
        authentication = self.headers.get("Authorization", "")
        expected = f"Bearer {self.server.code}"
        if not hmac.compare_digest(authentication.encode(), expected.encode()):
            self.reply(401)
            return
        if not self.server.conversion_lock.acquire(blocking=False):
            self.reply(429)
            return
        try:
            pages = self.read_pages()
            if pages is not None:
                self.convert(pages)
        finally:
            self.server.conversion_lock.release()

    def read_pages(self):
        if self.headers.get_content_type() != "application/json":
            self.reply(415)
            return None
        try:
            size = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.reply(400)
            return None
        if not (1 <= size <= MAX_BODY):
            self.reply(413)
            return None
        try:
            data = json.loads(self.rfile.read(size))
            samples = data["pages"] if isinstance(data, dict) else None
            if not isinstance(samples, list) or not 1 <= len(samples) <= MAX_PAGES:
                raise ValueError("Invalid page count")
            pages = [base64.b64decode(page, validate=True) for page in samples]
            if any(not page.startswith(PNG_SIGNATURE) for page in pages):
                raise ValueError("Expected PNG pages")
            return pages
        except (ValueError, KeyError, TypeError, binascii.Error, TimeoutError):
            self.reply(400)
            return None

    def convert(self, pages):
        with TemporaryDirectory(prefix="piano-recognition-") as temp:
            folder = Path(temp)
            paths = []
            for index, page in enumerate(pages, start=1):
                path = folder / f"page-{index}.png"
                path.write_bytes(page)
                paths.append(path)
            output = folder / "score.musicxml"
            command = ["/usr/bin/swift", str(CONVERTER), "-o", str(output)]
            if self.server.audiveris:
                command += ["--audiveris", str(self.server.audiveris)]
            command += [str(path) for path in paths]
            with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  start_new_session=True) as process:
                try:
                    diagnostic, _ = process.communicate(timeout=180)
                except subprocess.TimeoutExpired:
                    try:
                        os.killpg(process.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    process.communicate()
                    self.reply(422)
                    return
            if process.returncode or not output.is_file() or output.stat().st_size > MAX_XML:
                if diagnostic:
                    self.log_error("%s", diagnostic.decode(errors="replace").strip())
                self.reply(422)
                return
            self.reply(200, output.read_bytes())

    def reply(self, status, body=b""):
        try:
            self.send_response(status)
            self.send_header("Content-Type", "application/xml; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            if body:
                self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError, TimeoutError):
            pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lan", action="store_true", help="accept requests from devices on the local network")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--audiveris", type=Path, help="path to the Audiveris executable")
    args = parser.parse_args()
    if not 1 <= args.port <= 65535:
        parser.error("port must be between 1 and 65535")
    if args.audiveris:
        args.audiveris = args.audiveris.expanduser().resolve()
        if not args.audiveris.is_file() or not os.access(args.audiveris, os.X_OK):
            parser.error("--audiveris must point to an executable")
    if not CONVERTER.is_file():
        parser.error(f"converter not found at {CONVERTER}")
    host = "0.0.0.0" if args.lan else "127.0.0.1"
    with ThreadingHTTPServer((host, args.port), RecognitionHandler) as server:
        server.code = secrets.token_urlsafe(9)
        server.audiveris = args.audiveris
        server.conversion_lock = Lock()
        print(f"此 Mac 和模拟器使用 http://localhost:{args.port}", flush=True)
        if args.lan:
            local_name = subprocess.run(["/usr/sbin/scutil", "--get", "LocalHostName"],
                                        capture_output=True, text=True).stdout.strip()
            name = local_name or socket.gethostname().removesuffix(".local")
            print(f"同一网络的 iPhone/iPad 使用 http://{name}.local:{args.port}", flush=True)
        print(f"连接码 {server.code}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
