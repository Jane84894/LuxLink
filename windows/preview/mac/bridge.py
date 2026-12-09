#!/usr/bin/env python3
"""Opt-in Mac endpoint for a paired Windows LuxLink controller."""
import argparse
import base64
import ctypes as c
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, HTTPServer
import hmac
import ipaddress
import json
import os
from pathlib import Path
import re
import socketserver
import ssl
import stat
import subprocess
import sys
import threading
import time
from pairing import Pairing

HELPER = "/Applications/LuxLink.app/Contents/MacOS/LuxLink"
CG = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"
PATH = "/v1/restore"
NETWORKS = tuple(map(ipaddress.ip_network, ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10")))


class NotReady(Exception):
    pass


@dataclass(frozen=True)
class Monitor:
    id: int
    vendor: int
    model: int
    serial: int


class Displays:
    def __init__(self):
        lib = c.CDLL(CG)
        self._known = lib.CGSGetDisplayList
        self._active = lib.CGGetActiveDisplayList
        for getter in (self._known, self._active):
            getter.argtypes = (c.c_uint32, c.POINTER(c.c_uint32), c.POINTER(c.c_uint32))
            getter.restype = c.c_int32
        self._vendor, self._model, self._serial, self._builtin = (
            lib.CGDisplayVendorNumber, lib.CGDisplayModelNumber,
            lib.CGDisplaySerialNumber, lib.CGDisplayIsBuiltin,
        )
        for getter in (self._vendor, self._model, self._serial, self._builtin):
            getter.argtypes = (c.c_uint32,)
            getter.restype = c.c_uint32

    @staticmethod
    def _ids(getter):
        found, size = (c.c_uint32 * 64)(), c.c_uint32()
        if getter(len(found), found, c.byref(size)) != 0 or size.value > len(found):
            raise NotReady("Cannot read display list")
        return list(found[:size.value])

    def known(self):
        return [
            Monitor(i, self._vendor(i), self._model(i), self._serial(i))
            for i in self._ids(self._known) if i and not self._builtin(i)
        ]

    def active(self):
        ids = self._ids(self._active)
        return any(self._builtin(i) for i in ids), set(ids)


class Restore:
    def __init__(self, displays, invoke, vendor=25001, model=12294, serial=None, timeout=8,
                 monotonic=time.monotonic, sleep=time.sleep):
        self.displays, self.invoke = displays, invoke
        self.vendor, self.model, self.serial = vendor, model, serial
        self.timeout, self.monotonic, self.sleep = timeout, monotonic, sleep
        self.lock = threading.Lock()

    def paired(self):
        matches = [
            m for m in self.displays.known()
            if m.vendor == self.vendor and m.model == self.model
            and (self.serial is None or self.serial == m.serial)
        ]
        if len(matches) != 1:
            raise NotReady("Paired monitor cannot be uniquely identified")
        return matches[0]

    def __call__(self):
        if not self.lock.acquire(blocking=False):
            raise NotReady("A restore is already in progress")
        try:
            end = self.monotonic() + self.timeout
            first = self.paired()
            internal, ids = self.displays.active()
            if not internal:
                raise NotReady("No active built-in Mac screen")
            pinned = first.serial or self.serial
            if first.id not in ids:
                self.invoke(first, self.remaining(end))
            stable_since = None
            while self.remaining(end) > 0:
                try:
                    current = self.paired()
                    internal, ids = self.displays.active()
                    if not internal:
                        raise NotReady("Built-in screen went offline")
                    ready = current.id in ids and (not pinned or current.serial == pinned)
                except NotReady:
                    ready = False
                if ready:
                    if stable_since is None:
                        stable_since = self.monotonic()
                    elif self.monotonic() - stable_since >= 0.75:
                        return
                else:
                    stable_since = None
                self.sleep(min(0.2, self.remaining(end)))
        finally:
            self.lock.release()

    def remaining(self, end):
        left = end - self.monotonic()
        if left <= 0:
            raise NotReady("Timed out waiting for the Mac display")
        return left


def invoke_luxlink(monitor, timeout):
    payload = base64.b64encode(json.dumps([{
        "vendor": monitor.vendor, "model": monitor.model, "serial": monitor.serial,
    }], separators=(",", ":")).encode()).decode()
    try:
        result = subprocess.run([HELPER, "--restore-desktop", payload],
                                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise NotReady("LuxLink helper could not complete") from exc
    if result.returncode != 0:
        raise NotReady("LuxLink helper declined to restore the monitor")


def read_token(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        fs = os.fstat(fd)
        if not stat.S_ISREG(fs.st_mode) or fs.st_uid != os.getuid() or fs.st_mode & 0o077:
            raise ValueError("Token file must be a regular file, owned by this user, permission 0600")
        value = os.read(fd, 128).decode("ascii").strip()
    finally:
        os.close(fd)
    if not re.fullmatch(r"[0-9a-f]{64}", value):
        raise ValueError("Expected 32 random bytes encoded as 64 lowercase hex digits")
    return value


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"
    server_version = "LuxLinkBridge"
    sys_version = ""

    def log_message(self, *_args):
        pass

    def send_json(self, status, state):
        data = json.dumps(state if isinstance(state, dict) else {"state": state}, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        pairing = self.server.pairing
        if pairing and self.path in {"/v1/pair/begin", "/v1/pair/reveal", "/v1/pair/confirm", "/v1/pair/poll"}:
            lengths = self.headers.get_all("Content-Length", [])
            if len(lengths) != 1 or not re.fullmatch(r"[1-9][0-9]{0,2}", lengths[0]) or int(lengths[0]) > 512 or self.headers.get_all("Transfer-Encoding"):
                return self.send_json(400, "invalid")
            try:
                payload = json.loads(self.rfile.read(int(lengths[0])))
                if not isinstance(payload, dict):
                    return self.send_json(400, "invalid")
                status, result = pairing.handle(self.client_address[0], self.path.rsplit("/", 1)[1], payload)
            except (OSError, ValueError, RecursionError):
                return self.send_json(400, "invalid")
            return self.send_json(status, result)
        if self.path != PATH:
            return self.send_json(404, "not_found")
        auth = self.headers.get_all("Authorization", [])
        if len(auth) != 1 or not (
            pairing.auth(self.client_address[0], auth[0].encode()) if pairing
            else hmac.compare_digest(auth[0].encode(), self.server.authorization)
        ):
            return self.send_json(401, "unauthorized")
        length = self.headers.get_all("Content-Length", [])
        if length not in ([], ["0"]) or self.headers.get_all("Transfer-Encoding"):
            self.send_response(400)
            self.send_header("Content-Length", "0")
            self.send_header("Connection", "close")
            self.end_headers()
            return
        try:
            self.server.restore()
        except NotReady as exc:
            print(f"Restore not confirmed: {exc}", file=sys.stderr)
            return self.send_json(503, "not_ready")
        except Exception:
            print("Unexpected failure while restoring", file=sys.stderr)
            return self.send_json(500, "not_ready")
        return self.send_json(200, "active")

    def do_GET(self):
        self.send_json(405, "method_not_allowed")


class Server(socketserver.ThreadingMixIn, HTTPServer):
    daemon_threads = True

    def __init__(self, address, context, token, peer, restore, pairing=None):
        self.context, self.peer, self.restore = context, str(peer), restore
        self.pairing = pairing
        self.authorization = f"Bearer {token}".encode()
        self.slots = threading.BoundedSemaphore(4)
        super().__init__(address, Handler)

    def verify_request(self, request, client_address):
        if not self.pairing:
            return self.peer == client_address[0]
        if not self.pairing.local(client_address[0]):
            return False
        return bool(self.pairing.open() or self.pairing.read("peer.json").get("peer") == client_address[0])

    def process_request(self, request, client_address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except Exception:
            self.slots.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            request.settimeout(3)
            with self.context.wrap_socket(request, server_side=True) as tls:
                self.finish_request(tls, client_address)
        except (OSError, ValueError):
            pass
        finally:
            request.close()
            self.slots.release()


def allowed(addr):
    return addr.is_loopback or any(addr in n for n in NETWORKS)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--exit-with-parent", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--inspect", action="store_true", help="report paired monitor and active status without making changes")
    parser.add_argument("--bind", type=ipaddress.IPv4Address, default=ipaddress.IPv4Address("127.0.0.1"))
    parser.add_argument("--peer", type=ipaddress.IPv4Address, help="only this Windows IPv4 address may connect")
    parser.add_argument("--port", type=int, default=47381)
    parser.add_argument("--cert", type=Path)
    parser.add_argument("--key", type=Path)
    parser.add_argument("--token-file", type=Path)
    parser.add_argument("--pairing-dir", type=Path)
    parser.add_argument("--serial", type=int, help="optional locally enrolled monitor serial")
    args = parser.parse_args()
    try:
        restore = Restore(Displays(), invoke_luxlink, serial=args.serial)
        if args.inspect:
            paired = restore.paired()
            builtin, active = restore.displays.active()
            print(f"Paired Mi Monitor: serial={paired.serial}; built_in_active={builtin}; external_active={paired.id in active}")
            return
        if not args.cert or not args.key or not (args.token_file or args.pairing_dir):
            parser.error("--cert, --key and either --token-file or --pairing-dir are required")
        if not Path(HELPER).is_file():
            raise ValueError("The installed LuxLink build with the restore helper is required")
        peer = args.peer or (args.bind if args.bind.is_loopback else None)
        if args.pairing_dir and (args.peer or args.token_file):
            parser.error("--pairing-dir replaces --peer and --token-file")
        if not allowed(args.bind) or (not args.pairing_dir and (not peer or not allowed(peer) or args.bind.is_loopback != peer.is_loopback)):
            parser.error("Use loopback or explicitly enroll a private-network bind address and peer")
        token = read_token(args.token_file) if args.token_file else None
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(args.cert, args.key)
        pairing = Pairing(args.pairing_dir, args.cert.read_text(), args.bind) if args.pairing_dir else None
        with Server((str(args.bind), args.port), context, token, peer, restore, pairing) as server:
            if pairing:
                threading.Thread(target=pairing.discovery, args=(server.server_port,), daemon=True).start()
            if args.exit_with_parent:
                parent = os.getppid()
                if parent <= 1:
                    raise ValueError("The pairing window is not running")
                def watch_parent():
                    while os.getppid() == parent:
                        time.sleep(0.5)
                    server.shutdown()
                threading.Thread(target=watch_parent, daemon=True).start()
            print(f"LuxLink bridge listening on {args.bind}:{args.port}; only paired peer is accepted.", flush=True)
            try:
                server.serve_forever()
            finally:
                if pairing:
                    pairing.stop.set()
    except KeyboardInterrupt:
        pass
    except (OSError, ValueError, NotReady) as exc:
        parser.exit(2, f"{exc}\n")


if __name__ == "__main__":
    main()
