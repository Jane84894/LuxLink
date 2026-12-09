"""Locally-approved pairing for LuxLink's single paired Windows peer."""
import hashlib
import hmac
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import socket
import ssl
import stat
import subprocess
import tempfile
import threading
import time

HEX32 = re.compile(r"[0-9a-f]{32}")
HEX64 = re.compile(r"[0-9a-f]{64}")
DISCOVERY = b"LUXLINK-PAIR-1 "
REPLY = b"LUXLINK-MAC-1 "


def connected_subnet(bind):
    if bind.is_loopback:
        return ipaddress.IPv4Network("127.0.0.0/8")
    output = subprocess.check_output(["/sbin/ifconfig", "-a"], text=True, timeout=3)
    for block in re.split(r"(?m)^(?=\S)", output):
        flags = block.split("\n", 1)[0]
        if "UP," not in flags or "POINTOPOINT" in flags or "LOOPBACK" in flags:
            continue
        for ip, mask in re.findall(r"(?m)^\s+inet (\S+) netmask (0x[0-9a-fA-F]+)", block):
            if ip == str(bind):
                return ipaddress.IPv4Network((ip, str(ipaddress.IPv4Address(int(mask, 16)))), strict=False)
    raise ValueError("Select an active Mac LAN IPv4 address")


class Pairing:
    def __init__(self, directory, certificate, bind):
        self.directory = Path(directory)
        ds = self.directory.lstat()
        if not stat.S_ISDIR(ds.st_mode) or ds.st_uid != os.getuid() or ds.st_mode & 0o077:
            raise ValueError("Pairing directory must be a private folder (0700)")
        pem = re.search(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", certificate, re.S)
        if not pem:
            raise ValueError("Missing TLS leaf certificate")
        self.pin = hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem.group())).digest()
        self.subnet = connected_subnet(bind)
        self.bind = bind
        self.session = None
        self.attempts = 0
        self.window = None
        self.lock = threading.Lock()
        self.stop = threading.Event()

    def local(self, peer):
        try:
            ip = ipaddress.IPv4Address(peer)
            return ip in self.subnet and (ip.is_loopback or ip != self.bind)
        except ValueError:
            return False

    def read(self, name):
        try:
            fd = os.open(self.directory / name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            try:
                md = os.fstat(fd)
                if not stat.S_ISREG(md.st_mode) or md.st_uid != os.getuid() or md.st_mode & 0o077:
                    return {}
                data = os.read(fd, 4097)
                result = json.loads(data) if len(data) <= 4096 else None
            finally:
                os.close(fd)
        except (OSError, ValueError):
            return {}
        return result if isinstance(result, dict) else {}

    def put(self, name, value):
        fd, tmp = tempfile.mkstemp(dir=self.directory)
        try:
            with os.fdopen(fd, "w") as f:
                json.dump(value, f)
                f.flush()
                os.fsync(f.fileno())
            os.replace(tmp, self.directory / name)
        finally:
            if os.path.exists(tmp):
                os.unlink(tmp)

    def open(self):
        obj = self.read("open.json")
        window, exp = obj.get("window"), obj.get("expires")
        if not isinstance(window, str) or not HEX32.fullmatch(window) or type(exp) is not int:
            return None
        if not time.time() < exp <= time.time() + 61:
            return None
        return window, exp

    def auth(self, peer, header):
        result = self.read("peer.json")
        token = result.get("token")
        return (result.get("peer") == peer and isinstance(token, str) and HEX64.fullmatch(token)
                and hmac.compare_digest(header, ("Bearer " + token).encode()))

    def handle(self, peer, action, data):
        with self.lock:
            now = self.open()
            if not self.local(peer) or not now:
                return 403, {"state": "closed"}
            window, expires = now
            if window != self.window:
                self.session = None
                self.attempts = 0
                self.window = window
            nonce = data.get("nonce")
            if not isinstance(nonce, str) or not HEX64.fullmatch(nonce):
                return 400, {"state": "invalid"}
            if action == "begin":
                if self.session:
                    return 409, {"state": "busy"}
                if self.attempts >= 4:
                    return 429, {"state": "limited"}
                self.attempts += 1
                ident, challenge = secrets.token_hex(16), secrets.token_hex(32)
                self.session = {"peer": peer, "id": ident, "commit": nonce, "challenge": challenge,
                                "nonce": None, "confirmed": False, "token": None}
                return 200, {"id": ident, "challenge": challenge}
            s = self.session
            if not s or s["peer"] != peer or s["id"] != data.get("id"):
                return 403, {"state": "invalid"}
            if action == "reveal":
                if s["nonce"] is not None or not hmac.compare_digest(
                        s["commit"], hashlib.sha256(bytes.fromhex(nonce)).hexdigest()):
                    return 403, {"state": "invalid"}
                code = int.from_bytes(hashlib.sha256(b"LuxLink Pair 1\x00" + self.pin +
                        bytes.fromhex(nonce) + bytes.fromhex(s["challenge"])).digest()[:4], "big") % 1000000
                self.put("pending.json", {"window": window, "id": s["id"], "peer": peer,
                                          "code": f"{code:06d}", "expires": expires})
                s["nonce"] = nonce
                return 200, {"state": "pending"}
            if not s["nonce"] or not hmac.compare_digest(s["nonce"], nonce):
                return 403, {"state": "invalid"}
            if action == "confirm":
                s["confirmed"] = True
                return 200, {"state": "pending"}
            if not s["confirmed"]:
                return 403, {"state": "unconfirmed"}
            approve = self.read("approve.json")
            if approve.get("window") != window or approve.get("id") != s["id"]:
                return 200, {"state": "pending"}
            if not s["token"]:
                token = secrets.token_hex(32)
                self.put("peer.json", {"peer": peer, "token": token})
                s["token"] = token
            return 200, {"state": "paired", "token": s["token"]}

    def discovery(self, port):
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as receiver, socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sender:
            receiver.bind(("127.0.0.1" if self.bind.is_loopback else "", port))
            receiver.settimeout(0.5)
            sender.bind((str(self.bind), 0))
            name = re.sub(r"[^\w .-]", "", socket.gethostname())[:48] or "Mac"
            last = 0
            while not self.stop.is_set():
                try:
                    raw, remote = receiver.recvfrom(128)
                    nonce = raw[len(DISCOVERY):]
                    now = time.monotonic()
                    if now - last < .15 or not self.open() or not self.local(remote[0]) or not raw.startswith(DISCOVERY):
                        continue
                    if re.fullmatch(rb"[0-9a-f]{32}", nonce):
                        last = now
                        sender.sendto(REPLY + nonce + b" " + name.encode("utf-8"), remote)
                except socket.timeout:
                    pass
                except OSError:
                    if not self.stop.is_set():
                        raise
