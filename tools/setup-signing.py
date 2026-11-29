#!/usr/bin/python3
"""Create a persistent project-only signing identity. No system trust changes."""
import os
from pathlib import Path
import secrets
import subprocess

root = Path(__file__).resolve().parents[1]
directory = root / ".signing"
directory.mkdir(mode=0o700, exist_ok=True)
directory.chmod(0o700)
keychain = directory / "linkdesk.keychain-db"
password_file = directory / "password"
cert = directory / "certificate.pem"
def run(args):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if result.returncode:
        raise RuntimeError(result.stderr.decode(errors="replace")[-1000:])
    return result.stdout

if not keychain.exists():
    password = secrets.token_urlsafe(32)
    password_file.write_text(password)
    password_file.chmod(0o600)
    config = directory / "certificate.conf"
    config.write_text("""[req]
distinguished_name=subject
x509_extensions=extensions
prompt=no
[subject]
CN=LinkDesk Local Development
O=LinkDesk Local Project
[extensions]
basicConstraints=critical,CA:TRUE
keyUsage=critical,digitalSignature,keyCertSign
extendedKeyUsage=critical,codeSigning
subjectKeyIdentifier=hash
authorityKeyIdentifier=keyid:always
""")
    private_key, package = directory / "private.pem", directory / "identity.p12"
    try:
        run(["/usr/bin/openssl", "req", "-new", "-newkey", "rsa:2048", "-x509", "-nodes", "-days", "3650",
             "-config", str(config), "-keyout", str(private_key), "-out", str(cert)])
        private_key.chmod(0o600)
        # Passwords are generated only for this project; never displayed or added to source control.
        environment = dict(os.environ, LINKDESK_SIGNING_PASSWORD=password)
        subprocess.run(["/usr/bin/openssl", "pkcs12", "-export", "-inkey", str(private_key), "-in", str(cert),
                        "-out", str(package), "-passout", "env:LINKDESK_SIGNING_PASSWORD"], env=environment, check=True, capture_output=True)
        run(["/usr/bin/security", "create-keychain", "-p", password, str(keychain)])
        run(["/usr/bin/security", "unlock-keychain", "-p", password, str(keychain)])
        run(["/usr/bin/security", "import", str(package), "-k", str(keychain), "-P", password, "-x", "-T", "/usr/bin/codesign"])
        run(["/usr/bin/security", "set-key-partition-list", "-S", "apple-tool:,apple:", "-s", "-k", password, str(keychain)])
        run(["/usr/bin/security", "set-keychain-settings", "-lut", "21600", str(keychain)])
    finally:
        private_key.unlink(missing_ok=True)
        package.unlink(missing_ok=True)
else:
    password = password_file.read_text()
    run(["/usr/bin/security", "unlock-keychain", "-p", password, str(keychain)])

fingerprint = run(["/usr/bin/openssl", "x509", "-in", str(cert), "-noout", "-fingerprint", "-sha1"]).decode().split("=")[1].strip().replace(":", "")
(directory / "identity").write_text(fingerprint)
print("Project signing identity ready; fingerprint:", fingerprint)
