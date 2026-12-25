#!/bin/bash
# acceptance test of the ejabberd appliance, on a booted machine
set -euo pipefail

result=${TKL_TEST_RESULT:?}
password=${TKL_TEST_APP_PASS:?}
conf=/etc/ejabberd/ejabberd.yml
work=$(mktemp -d /tmp/ejabberd-v19.XXXXXX)
fail() { echo "ejabberd: $*" >&2; exit 1; }
domain=$(sed -n '/^hosts:/{n;s/.*"\(.*\)".*/\1/p}' $conf)
u1=tkl-test-a$$ u2=tkl-test-b$$ u3=tkl-test-c$$
cleanup() {
    for u in $u1 $u2 $u3; do ejabberdctl unregister $u "$domain" >/dev/null 2>&1 || true; done
    rm -rf "$work"
}
trap cleanup EXIT

# services and versions
for unit in ejabberd.service mariadb.service nginx.service turnkey-ejabberd-cert.path; do
    systemctl --quiet is-active $unit || fail "$unit not running"
    systemctl --quiet is-enabled $unit || fail "$unit not enabled"
done
version=$(dpkg-query -W -f '${Version}' ejabberd)
[[ $version == 26.07-* ]] || fail "unexpected version $version"
ejabberdctl status | grep -q 'is running' || fail "ejabberd does not answer"

# first boot: administrator, secrets, rights
ejabberdctl check_password admin "$domain" "$password" || fail "admin password refused"
! ejabberdctl check_password admin "$domain" turnkey || fail "default password accepted"
[ "$(ejabberdctl registered_users "$domain")" = admin ] || fail "unexpected accounts"
[ "$(stat -c '%U %G %a' $conf)" = 'ejabberd ejabberd 600' ] || fail "rights of $conf"
[ "$(stat -c '%U %G %a' /etc/ejabberd/ejabberd.pem)" = 'root ejabberd 640' ] \
    || fail "rights of the certificate"
[ "$(stat -c '%U %a %s' /var/lib/ejabberd/.erlang.cookie)" = 'ejabberd 400 65' ] || fail "Erlang cookie"
! mysql -N -B -e "SHOW GRANTS FOR 'ejabberd'@'localhost'" | grep 'ON \*\.\*' \
    | grep -v 'GRANT USAGE' || fail "database user with global privileges"
# (the eimp line is written every time ejabberd stops)
! grep -aE '\[(error|critical)\]' /var/log/ejabberd/ejabberd.log \
    | grep -v 'External eimp process' || fail "errors in the log"

# the Erlang ports are for this machine only
while read -r addr; do
    case $addr in
        127.0.0.1:*|\[::1\]:*) ;;
        *:22|*:25|*:80|*:443|*:3478|*:5222|*:5223|*:5269|*:5443|*:12320|*:12321) ;;
        *) fail "unexpected open port $addr" ;;
    esac
done < <(ss -Hltn | awk '{print $4}')

# certificate: a new one reaches ejabberd by itself
served() { openssl s_client -connect 127.0.0.1:5223 </dev/null 2>/dev/null \
    | openssl x509 -noout -fingerprint -sha256; }
nginx_cert() { openssl x509 -in /etc/ssl/private/cert.pem -noout -fingerprint -sha256; }
[ "$(served)" = "$(nginx_cert)" ] || fail "certificate not in use"
for name in "$domain" "conference.$domain" "upload.$domain"; do
    openssl x509 -in /etc/ssl/private/cert.pem -noout -checkhost "$name" | grep -q 'does match' \
        || fail "certificate not for $name"
done
cp -a /etc/ssl/private/cert.pem /etc/ssl/private/cert.key "$work/"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=$domain" \
    -keyout "$work/new.key" -out "$work/new.crt" 2>/dev/null
cat "$work/new.key" >/etc/ssl/private/cert.key
cat "$work/new.crt" "$work/new.key" >/etc/ssl/private/cert.pem
for _ in {1..20}; do sleep 1; [ "$(served)" != "$(nginx_cert)" ] || break; done
[ "$(served)" = "$(nginx_cert)" ] || fail "new certificate not loaded"
cat "$work/cert.key" >/etc/ssl/private/cert.key
cat "$work/cert.pem" >/etc/ssl/private/cert.pem
for _ in {1..20}; do sleep 1; [ "$(served)" != "$(nginx_cert)" ] || break; done
[ "$(served)" = "$(nginx_cert)" ] || fail "old certificate not restored"

# web: only what clients need on port 443
web() { curl -ksS -m 20 --resolve "$domain:443:127.0.0.1" --resolve "$domain:80:127.0.0.1" \
    --resolve "$domain:5443:127.0.0.1" "$@"; }
code() { web -o /dev/null -w '%{http_code}' "$@"; }
[ "$(code "http://$domain/invites/")" = 301 ] || fail "HTTP is not redirected"
[ "$(code "https://$domain/")" = 200 ] || fail "home page"
[ "$(code "https://$domain/invites/")" = 200 ] || fail "invitations page"
web "https://$domain/.well-known/host-meta" | grep -qF "wss://$domain/ws" || fail "host-meta"
web "https://$domain/.well-known/host-meta.json" | grep -qF "https://$domain/bosh" || fail "host-meta.json"
for p in admin admin/ api/status api/registered_users register captcha; do
    [ "$(code "https://$domain/$p")" = 404 ] || fail "/$p reachable on port 443"
done
[ "$(web --http1.1 -o /dev/null -w '%{http_code}' -m 5 -H 'Connection: Upgrade' \
    -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
    -H 'Sec-WebSocket-Protocol: xmpp' -H "Origin: https://$domain" \
    -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' "https://$domain/ws" 2>/dev/null || true)" = 101 ] \
    || fail "WebSocket"
[ "$(code "https://$domain:5443/admin/")" = 401 ] || fail "administration open without password"
[ "$(code -u "admin@$domain:$password" "https://$domain:5443/admin/")" = 200 ] || fail "administration"

# invitation: page with the apps, then registration with the link
invite=$(ejabberdctl generate_invite_with_username $u3 "$domain")
token=$(grep -oE "https://$domain/invites/[A-Za-z0-9_-]+" <<<"$invite" | head -1)
[ -n "$token" ] || fail "no invitation link: $invite"
web "$token" >"$work/invite.html"
grep -q Gajim "$work/invite.html" && grep -q Conversations "$work/invite.html" \
    || fail "invitation page"
asset=$(grep -oE '/invites/static/[^"]+' "$work/invite.html" | head -1)
[ "$(code "https://$domain$asset")" = 200 ] || fail "invitation page: $asset"

ejabberdctl register $u1 "$domain" "$password" >/dev/null
ejabberdctl register $u2 "$domain" "$password" >/dev/null

cat >"$work/xmpp.py" <<'PY'
# minimal XMPP client: login, messages, file upload, registration
import base64, os, re, socket, ssl, sys, urllib.request
import http.client
D, PW, U1, U2, U3, TOKEN = (os.environ[k] for k in ('D', 'PW', 'U1', 'U2', 'U3', 'TOKEN'))
ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE

class X:
    def __init__(self, direct=False):
        self.s = socket.create_connection(('127.0.0.1', 5223 if direct else 5222), 15); self.b = ''
        if direct:
            self.s = ctx.wrap_socket(self.s, server_hostname=D); self.open()
        else:
            f = self.open()
            assert '<starttls' in f and '<required' in f and '<mechanism' not in f, f
            self.tx("<starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>"); self.rx('<proceed')
            self.s = ctx.wrap_socket(self.s, server_hostname=D); self.b = ''; self.f = self.open()
    def tx(self, t): self.s.sendall(t.encode())
    def rx(self, *want):
        while not any(re.search(w, self.b, re.S) for w in want):
            d = self.s.recv(65536)
            if not d: raise EOFError(self.b)
            self.b += d.decode()
        r, self.b = self.b, ''
        return r
    def open(self):
        self.tx(f"<?xml version='1.0'?><stream:stream to='{D}' version='1.0' xmlns='jabber:client' "
                "xmlns:stream='http://etherx.jabber.org/streams'>")
        return self.rx('</stream:features>')
    def login(self, user, pw):
        a = base64.b64encode(f'\0{user}\0{pw}'.encode()).decode()
        self.tx(f"<auth xmlns='urn:ietf:params:xml:ns:xmpp-sasl' mechanism='PLAIN'>{a}</auth>")
        if '<success' not in self.rx('<success[^>]*>', '</failure>'): return False
        self.open(); self.iq('set', "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><resource>t</resource></bind>")
        self.tx('<presence/>'); return True
    def iq(self, kind, body, to=''):
        self.tx(f"<iq type='{kind}' id='q1'{to and f' to={chr(39)}{to}{chr(39)}'}>{body}</iq>")
        return self.rx(r"<iq[^>]*id='q1'.*?(</iq>|/>)")

assert not X().login(U1, 'wrong'), 'wrong password accepted'
a, b = X(), X(direct=True)
assert a.login(U1, PW) and b.login(U2, PW), 'login refused'
b.rx('<presence'); text = 'ciao àèì €'
a.tx(f"<message to='{U2}@{D}' type='chat' id='m1'><body>{text}</body></message>")
assert text in b.rx('</message>'), 'message not received'

# message for a user who is not connected, then the history on the server
b.s.close()
a.tx(f"<message to='{U2}@{D}' type='chat' id='m2'><body>offline-text</body></message>")
import time; time.sleep(3)
b = X(); assert b.login(U2, PW); b.rx('offline-text')
b.tx("<iq type='set' id='h1'><query xmlns='urn:xmpp:mam:2'/></iq>")
h = b.rx(r"id='h1'.*?</iq>"); assert text in h and 'offline-text' in h, 'no history: ' + h

# group chat
r = a.iq('get', "<query xmlns='http://jabber.org/protocol/disco#items'/>", D)
assert f'conference.{D}' in r and f'upload.{D}' in r, r

# file: slot, upload and download through port 443
data = os.urandom(3 << 20)
r = a.iq('get', f"<request xmlns='urn:xmpp:http:upload:0' filename='a.bin' size='{len(data)}'/>", f'upload.{D}')
put, get = re.search("<put url='([^']+)", r)[1], re.search("<get url='([^']+)", r)[1]
base = f'https://{D}'
assert put.startswith(base + '/upload/') and get.startswith(base + '/upload/'), r
def web(method, url, body=None):
    c = http.client.HTTPSConnection('127.0.0.1', 443, context=ctx, timeout=30)
    c.request(method, url[len(base):], body, {'Host': D}); q = c.getresponse(); return q.status, q.read()
assert web('PUT', put, data)[0] == 201, 'upload refused'
assert web('GET', get) == (200, data), 'download differs'
assert web('PUT', base + '/upload/x/y/z', b'x')[0] >= 400, 'upload without permission'

# registration: closed, open only with an invitation, which works once
def register(user, token=None):
    c = X()
    if token:
        r = c.iq('set', f"<preauth xmlns='urn:xmpp:pars:0' token='{token}'/>")
        if "type='result'" not in r: return False
    r = c.iq('set', f"<query xmlns='jabber:iq:register'><username>{user}</username><password>{PW}</password></query>")
    return "type='result'" in r
assert not register(U3), 'registration open to anybody'
assert not register(U3, 'wrong-token'), 'wrong invitation accepted'
assert register(U3, TOKEN), 'invitation refused'
assert X().login(U3, PW), 'invited user cannot log in'
assert not register(U3 + 'x', TOKEN), 'invitation used twice'
print('xmpp ok')
PY
D=$domain PW=$password U1=$u1 U2=$u2 U3=$u3 TOKEN=${token##*/} \
    timeout 120 python3 "$work/xmpp.py" || fail "XMPP test"

# STUN answers
python3 - <<'PY' || fail "STUN"
import os, socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(5); t = os.urandom(12)
s.sendto(b'\0\1\0\0\x21\x12\xa4\x42' + t, ('127.0.0.1', 3478))
r = s.recv(600); assert r[:2] == b'\1\1' and r[8:20] == t
PY

# still there after a restart
systemctl restart ejabberd.service
ejabberdctl started
ejabberdctl check_password $u3 "$domain" "$password" || fail "account lost at restart"

cat >"$result" <<EOF
package_source=Debian trixie-backports
installed_version=$version
runtime_checks=services, first boot secrets, local Erlang ports, certificate renewal, web paths, administration, invitations, login on 5222 and 5223, messages, offline messages, history, file upload, closed registration, STUN, restart
EOF
