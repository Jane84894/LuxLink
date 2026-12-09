"""Loopback cross-language handshake test. Never imports a display implementation into the handler."""
import hashlib
import json
import os
from pathlib import Path
import secrets
import shutil
import ssl
import subprocess
import sys
import tempfile
import threading

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "mac"))
from bridge import Server

with tempfile.TemporaryDirectory() as tmp:
    t = Path(tmp)
    cert, key = t / "cert.pem", t / "key.pem"
    config = t / "openssl.cnf"
    config.write_text("[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=ext\n[dn]\nCN=localhost\n[ext]\nsubjectAltName=IP:127.0.0.1\n")
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-sha256", "-nodes",
                    "-days", "1", "-config", str(config), "-keyout", str(key), "-out", str(cert)],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(cert, key)
    token = secrets.token_hex(32)
    calls = []
    with Server(("127.0.0.1", 0), ctx, token, "127.0.0.1", lambda: calls.append("fake restore")) as server:
        port = server.server_port
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            cfg = t / "client.json"
            cfg.touch(mode=0o600)
            cfg.write_text(json.dumps({
                "address": f"127.0.0.1:{port}",
                "certificate_sha256": hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest(),
                "token": token,
                "monitor_description": "Fake Mi Monitor",
            }))
            go = os.environ.get("GO", "go")
            if not shutil.which(go):
                raise SystemExit("Install Go or set GO to the absolute path of its executable.")
            subprocess.run([go, "test", "-count=1", "-run", "^TestDryRunIntegration$"],
                           cwd=ROOT.parent,
                           env=dict(os.environ, LUXLINK_DRY_RUN_CLIENT_CONFIG=str(cfg)), timeout=120, check=True)
            assert calls == ["fake restore"], calls
        finally:
            server.shutdown()
    print("Go client and Python listener authenticated over pinned HTTPS. Simulated one DDC write; no display changed.")
