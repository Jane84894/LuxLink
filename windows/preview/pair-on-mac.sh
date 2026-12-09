#!/bin/sh
# Prepare local pairing files without starting a server or changing the network.
set -eu
umask 077
if [ "$#" -ne 2 ]; then
  echo 'Usage: ./pair-on-mac.sh <Mac private IPv4> <Windows private IPv4>' >&2
  exit 2
fi
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
exec python3 - "$1" "$2" "$SCRIPT_DIR" <<'PY'
import hashlib, ipaddress, os, pathlib, secrets, shlex, ssl, subprocess, sys
from datetime import datetime

mac, windows = (ipaddress.IPv4Address(v) for v in sys.argv[1:3])
private = [ipaddress.IPv4Network(x) for x in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10")]
if not ((mac.is_loopback and windows.is_loopback) or (mac != windows and all(any(v in n for n in private) for v in (mac,windows)))):
    raise SystemExit("Use separate private IPv4 addresses for the two computers, or two loopback addresses for a local test.")
root = pathlib.Path.home()/"Library/Application Support/LuxLink Bridge/Pairings"
root.mkdir(parents=True, exist_ok=True)
date=datetime.now().strftime("%Y%m%d-%H%M%S")
d=root/date
d.mkdir(mode=0o700)
config=d/"cert.conf"
config.write_text(f"""[req]
prompt = no
distinguished_name = subject
x509_extensions = extension
[subject]
CN = LuxLink Bridge
[extension]
subjectAltName = IP:{mac}
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
""")
cert,key,token = [d/x for x in ("cert.pem","key.pem","token.txt")]
subprocess.run(["openssl","req","-x509","-newkey","rsa:3072","-sha256","-nodes","-days","90",
                "-config",str(config),"-keyout",str(key),"-out",str(cert)],check=True,
               stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
token.write_text(secrets.token_hex(32)+"\n")
digest=hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest()
(d/"fingerprint.txt").write_text(digest+"\n")
base=pathlib.Path(sys.argv[3])
args=["python3",str(base/"mac/bridge.py"),"--bind",str(mac),"--peer",str(windows),
      "--port","47381","--cert",str(cert),"--key",str(key),"--token-file",str(token)]
launcher=d/"start-bridge.command"
launcher.write_text("#!/bin/sh\nexec "+" ".join(shlex.quote(x) for x in args)+"\n")
launcher.chmod(0o700)
print("Files prepared in:",d)
print(f"Windows connects to https://{mac}:47381/v1/restore")
print("Certificate SHA-256:",digest)
print("Read the pairing token locally from token.txt when configuring Windows; never share the private key.")
print("No server has been started. Run start-bridge.command manually when ready; Ctrl+C stops it.")
PY
