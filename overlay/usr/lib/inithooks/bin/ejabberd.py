#!/usr/bin/python3
"""Set ejabberd domain and admin password

Option:
    --pass=     unless provided, will ask interactively
    --domain=   unless provided, will ask interactively
                DEFAULT=example.com
"""

import getopt
import os
import re
import socket
import subprocess
import sys

from libinithooks import inithooks_cache
from libinithooks.dialog_wrapper import Dialog

DEFAULT_DOMAIN = "example.com"
CONF = "/etc/ejabberd/ejabberd.yml"
CERT = "/etc/ssl/private/cert.pem"


def usage(s=None):
    if s:
        print("Error:", s, file=sys.stderr)
    print(f"Syntax: {sys.argv[0]} [options]", file=sys.stderr)
    print(__doc__, file=sys.stderr)
    sys.exit(1)


def ctl(*args):
    return subprocess.run(["ejabberdctl", *args], text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)


def certificate(domain):
    """New self-signed certificate if the present one is not for the domain.

    ejabberd refuses the clients that ask for its domain without a certificate
    for it. Certificates of an authority are not touched.
    """
    def x509(*args, check=True):
        return subprocess.run(["openssl", "x509", "-in", CERT, "-noout", *args],
                              text=True, check=check, capture_output=True).stdout

    subject, issuer = x509("-subject", "-issuer").splitlines()
    if subject.split("=", 1)[1] != issuer.split("=", 1)[1]:
        return
    # (the exit status tells the same only in some versions of openssl)
    if "does match" in x509("-checkhost", f"conference.{domain}", check=False):
        return
    subprocess.run(
        ["turnkey-make-ssl-cert", "--default", "--force", domain,
         *(f"{sub}.{domain}" for sub in ("conference", "pubsub", "upload")),
         socket.gethostname()], check=True)
    subprocess.run(["turnkey-ejabberd-cert"], check=True)
    subprocess.run(["systemctl", "try-restart", "nginx.service",
                    "webmin.service"], check=True)


def main():
    try:
        opts, _ = getopt.gnu_getopt(
            sys.argv[1:], "h", ["help", "pass=", "domain="])
    except getopt.GetoptError as e:
        usage(e)

    password = os.environ.get("APP_PASS", "")
    domain = ""
    for opt, val in opts:
        if opt in ("-h", "--help"):
            usage()
        elif opt == "--pass":
            password = val
        elif opt == "--domain":
            domain = val

    dialog = Dialog("TurnKey Linux - First boot configuration")

    if not domain:
        domain = dialog.get_input(
            "ejabberd domain",
            "Enter the domain of the chat addresses (user@domain).",
            DEFAULT_DOMAIN)
    if domain == "DEFAULT":
        domain = DEFAULT_DOMAIN
    domain = domain.lower()
    if not re.fullmatch(r"[a-z0-9-]+(\.[a-z0-9-]+)*", domain):
        usage("invalid domain")
    inithooks_cache.write("APP_DOMAIN", domain)

    if not password:
        password = dialog.get_password(
            "ejabberd password",
            f"Enter new password for the ejabberd 'admin@{domain}' account.")

    # the first host is the one of the appliance: others stay as they are
    with open(CONF) as fob:
        content = fob.read()
    old = re.search(r'(?m)^hosts:\n  - "([^"\n]+)"$', content)
    if not old:
        sys.exit(f"Error: no domain found in {CONF}")
    old = old[1]
    content = content.replace(f'hosts:\n  - "{old}"', f'hosts:\n  - "{domain}"', 1)
    content = content.replace(f'- "admin@{old}"', f'- "admin@{domain}"', 1)
    if f'- "admin@{domain}"' not in content:
        sys.exit(f"Error: no administrator found in {CONF}")
    with open(CONF, "w") as fob:
        fob.write(content)

    certificate(domain)
    subprocess.run(["systemctl", "restart", "ejabberd.service"], check=True)
    subprocess.run(["ejabberdctl", "started"], check=True)

    if ctl("check_account", "admin", domain).returncode == 0:
        res = ctl("change_password", "admin", domain, password)
    else:
        res = ctl("register", "admin", domain, password)
    if res.returncode:
        sys.exit(f"Error: {res.stdout}")
    if ctl("check_password", "admin", domain, password).returncode:
        sys.exit("Error: the password has not been set")


if __name__ == "__main__":
    main()
