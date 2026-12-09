"""End-to-end Go ⇄ Python pairing without real display, broadcast, or LAN listener."""
import json
import os
from pathlib import Path
import secrets
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import ipaddress

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT/"mac"))
from bridge import Server
from pairing import Pairing

with tempfile.TemporaryDirectory() as name:
    root=Path(name)
    cert,key=root/"cert.pem",root/"key.pem"
    conf=root/"openssl.cnf"
    conf.write_text("[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=ext\n[dn]\nCN=localhost\n[ext]\nsubjectAltName=IP:127.0.0.1\n")
    subprocess.run(["openssl","req","-x509","-newkey","rsa:2048","-nodes","-days","1","-config",str(conf),"-keyout",str(key),"-out",str(cert)],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version=ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(cert,key)
    pairing=Pairing(root,cert.read_text(),ipaddress.IPv4Address("127.0.0.1"))
    pairing.put("open.json", {"window":secrets.token_hex(16),"expires":int(time.time()+55)})
    calls=[]
    with Server(("127.0.0.1",0),context,None,None,lambda: calls.append(True),pairing) as server:
        threading.Thread(target=server.serve_forever,daemon=True).start()
        try:
            address=f"127.0.0.1:{server.server_port}"
            subprocess.run([os.environ.get("GO","go"),"test","-count=1","-run","^TestAutoPairAgainstMacMock$"],
                           cwd=ROOT.parent,env=dict(os.environ,LUXLINK_TEST_PAIR_DIR=str(root),LUXLINK_TEST_PAIR_ADDRESS=address),
                           timeout=90,check=True)
            assert calls == [True]
        finally:
            server.shutdown()
    print("Validated automatic pairing, matching comparison codes, both approvals, and one mock restore.")
