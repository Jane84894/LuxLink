"""Create a local certificate for a selected private interface, never start networking."""
import ipaddress
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile

os.umask(0o077)
addr = ipaddress.IPv4Address(sys.argv[1])
private = [ipaddress.IPv4Network(x) for x in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10")]
if not any(addr in block for block in private):
    sys.exit("Select a private IPv4 address.")
root = Path.home() / "Library/Application Support/LuxLink Bridge/Automatic" / str(addr)
root.mkdir(parents=True, mode=0o700, exist_ok=True)
mode = root.stat()
if mode.st_uid != os.getuid() or stat.S_IMODE(mode.st_mode) != 0o700 or root.is_symlink():
    sys.exit("Pairing directory must be private and owned by this user.")
cert, key = root / "cert.pem", root / "key.pem"
if cert.is_file() and key.is_file():
    print(root)
    sys.exit(0)
with tempfile.TemporaryDirectory(dir=root) as tmp:
    d = Path(tmp)
    cfg = d / "openssl.cnf"
    cfg.write_text(f"""[req]
prompt=no
distinguished_name=dn
x509_extensions=ext
[dn]
CN=LuxLink Mac Bridge
[ext]
subjectAltName=IP:{addr}
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
""")
    subprocess.run(["openssl","req","-x509","-newkey","rsa:3072","-sha256","-nodes",
                    "-days","365","-config",str(cfg),"-keyout",str(d/"key.pem"),
                    "-out",str(d/"cert.pem")],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    os.replace(d/"key.pem", key)
    os.replace(d/"cert.pem", cert)
print(root)
