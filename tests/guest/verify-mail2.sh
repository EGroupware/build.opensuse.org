# Checks of the egroupware-mail2 package (Stalwart), sourced by verify.sh (uses ok, bad, check, $TIMEOUT)
MDIR=/etc/egroupware-mail2
MDATA=/var/lib/egroupware-mail2
HOST=${TLS_HOST:-egw.test}
ROOTPW=$(sed -n 's/^EGW_DB_ROOT_PW=//p' /etc/egroupware-docker/.env)
dbroot() { docker exec -i egroupware-db mariadb -uroot -p"$ROOTPW" egroupware -N -e "$1" 2>/dev/null; }
envval() { sed -n "s/^$1=//p" $MDIR/.env; }
ADMIN="$(envval STALWART_SERVICE_USER):$(envval STALWART_SERVICE_PASSWORD)"
SVC="$(envval STALWART_SERVICE_USER):$(envval STALWART_SERVICE_PASSWORD)"
# JMAP management request through the webserver (own CA is trusted), $1 = user:password, $2 = methodCalls
jm() { curl -sS -m 60 -u "$1" -H 'Content-Type: application/json' https://$HOST/jmap/ -d "{\"using\":[\"urn:ietf:params:jmap:core\",\"urn:stalwart:jmap\",\"urn:ietf:params:jmap:mail\"],\"methodCalls\":$2}"; }

check "mail2: container egroupware-mail (Stalwart) running" test "$(docker inspect -f '{{.State.Running}}' egroupware-mail)" = true
echo "INFO: Stalwart $(docker inspect -f '{{.Config.Image}}' egroupware-mail) $(docker inspect -f '{{.Image}}' egroupware-mail | cut -c1-19) $(docker exec egroupware-mail stalwart --version 2>&1 | head -1)"
check "mail2: no egroupware-mail (Dovecot/Postfix) container" sh -c "! docker inspect egroupware-smtp >/dev/null 2>&1"

# configuration written by the package
check "mail2: docker-compose.override.yml created"            test -f $MDIR/docker-compose.override.yml
check "mail2: certificate and key present"       sh -c "test -s $MDIR/certificate.pem && test -s $MDIR/certificate.key"
check "mail2: certificate key readable by root and the group of the container (mode 640, 2000)" sh -c "[ \"\$(stat -c %a:%g $MDIR/certificate.key)\" = 640:2000 ]"
check "mail2: .env only readable by root (mode 600)"           test "$(stat -c %a $MDIR/.env)" = 600
check "mail2: random password of the service account generated (32 hex chars), no bootstrap admin left in .env" sh -c "! grep -q '^STALWART_ADMIN_' $MDIR/.env && echo '$(envval STALWART_SERVICE_PASSWORD)' | grep -qE '^[0-9a-f]{32}\$'"
check "mail2: STALWART_RECOVERY_ADMIN and public URL https://$HOST in .env" sh -c "grep -q '^STALWART_RECOVERY_ADMIN=admin:[0-9a-f]\{32\}\$' $MDIR/.env && grep -q '^STALWART_PUBLIC_URL=https://$HOST\$' $MDIR/.env"
check "mail2: data, blob store and config owned by uid:gid 2000" sh -c "[ \"\$(stat -c %u:%g $MDATA $MDATA/data $MDATA/blobs $MDATA/etc | sort -u)\" = 2000:2000 ]"
check "mail2: bootstrap finished (config.json written)"        test -s $MDATA/etc/config.json
check "mail2: webserver includes the proxy (app.d/egroupware-mail2.conf)" test -e /etc/nginx/app.d/egroupware-mail2.conf

# Stalwart behind the webserver (TLS and domain of EGroupware): JMAP needs authentication, the service account of EGroupware works
code=$(curl -s -o /dev/null -w '%{http_code}' https://$HOST/jmap/session)
check "mail2: https://$HOST/jmap/session answers (anonymous session $code)" sh -c "[ $code = 200 ] || [ $code = 401 ]"
check "mail2: .well-known/jmap redirects to the session" sh -c "curl -s -o /dev/null -w '%{http_code}' https://$HOST/.well-known/jmap | grep -qE '^30[0-9]\$'"
out=$(curl -s -o /tmp/session.json -w '%{http_code}' -u "$SVC" https://$HOST/jmap/session)
[ "$out" = 200 ] && ok "mail2: service account of EGroupware ($(envval STALWART_SERVICE_USER)) logs in via JMAP" || bad "mail2: service account login failed ($out): $(head -c 200 /tmp/session.json)"
check "mail2: JMAP session URLs use https://$HOST" sh -c "grep -q '\"apiUrl\":\"https://$HOST/jmap/\"' /tmp/session.json"
[ "$(curl -s -o /dev/null -w '%{http_code}' -u "$(envval STALWART_SERVICE_USER):wrong" https://$HOST/jmap/session)" = 401 ] && ok "mail2: wrong password is rejected (401)" || bad "mail2: wrong password was not rejected"

# what the bootstrap and jmap-setup.json configured
res=$(jm "$ADMIN" '[["x:Domain/get",{"ids":null},"d"],["x:BlobStore/get",{"ids":["singleton"]},"b"],["x:Account/get",{"ids":null},"a"]]')
echo "$res" | grep -q '"name":"egroupware.local"' && ok "mail2: initial domain egroupware.local exists" || bad "mail2: domain egroupware.local missing: ${res:0:300}"
echo "$res" | grep -q '"@type":"FileSystem"' && echo "$res" | grep -q '"path":"/var/blobs"' && ok "mail2: blob store is the filesystem /var/blobs" || bad "mail2: blob store is not the filesystem: ${res:0:300}"
echo "$res" | grep -q '"emailAddress":"stalwart@egroupware.local"' && ok "mail2: service account stalwart@egroupware.local exists" || bad "mail2: service account missing"
# Stalwart 1.3 blocks IPs after a few unknown URLs: the Docker network (source of the webserver proxy: its gateway) must be on the allow list
gw=$(docker network inspect -f '{{range .IPAM.Config}}{{.Gateway}} {{end}}' $(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' egroupware-mail) | awk '{print $1}')
res=$(jm "$ADMIN" '[["x:AllowedIp/get",{"ids":null},"a"]]')
echo "$res" | grep -q '"reason":"egroupware-mail2: Docker network"' && ok "mail2: Docker network of the container allowed in Stalwart (gateway $gw)" || bad "mail2: no allowed IP for the Docker network: ${res:0:300}"
for u in /wp-login.php /.env /x1 /x2 /x3 /x4 /x5 /x6 /x7 /x8 /x9; do curl -s -o /dev/null http://127.0.0.1:8081$u; done
check "mail2: JMAP session still answers via the host after requests for unknown URLs (gateway not blocked)" sh -c "[ \$(curl -s -o /dev/null -w '%{http_code}' https://$HOST/jmap/session) = 200 ] && [ \$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8081/jmap/session) = 200 ]"
# STALWART_OFFLINE=1 of mail2.sh: sender authentication, EHLO FQDN check and spam filter are disabled
res=$(jm "$ADMIN" '[["x:SenderAuth/get",{"ids":["singleton"]},"a"],["x:MtaStageEhlo/get",{"ids":["singleton"]},"b"],["x:SpamSettings/get",{"ids":["singleton"]},"c"]]')
n=$(echo "$res" | grep -o '"\(dkim\|spfEhlo\|spfFrom\|arc\|dmarc\|reverseIp\)Verify":{"match":{},"else":"disable"}' | wc -l)
[ "$n" = 6 ] && echo "$res" | grep -q '"rejectNonFqdn":{"match":{},"else":"false"}' && echo "$res" | grep -q '"enable":false' && ok "mail2: STALWART_OFFLINE=1 applied (sender auth, EHLO FQDN check, spam filter disabled)" || bad "mail2: STALWART_OFFLINE settings not applied ($n of 6 sender auth): ${res:0:400}"
# STALWART_WEBUI_URL of mail2.sh and the default update interval (never) were applied
res=$(jm "$ADMIN" '[["x:Application/get",{"ids":null},"a"]]')
echo "$res" | grep -q '"resourceUrl":"https://github.com/stalwartlabs/webui/releases/download/v2/webui.zip"' && echo "$res" | grep -q '"autoUpdateInterval":3153600000000' && ok "mail2: STALWART_WEBUI_URL applied (resourceUrl, autoUpdateInterval 3153600000000)" || bad "mail2: STALWART_WEBUI_URL not applied: ${res:0:300}"
cn=$(echo | openssl s_client -connect 127.0.0.1:993 2>/dev/null | openssl x509 -noout -subject 2>/dev/null)
case "$cn" in *"CN = $HOST"*|*"CN=$HOST"*) ok "mail2: IMAPS (993) serves a certificate for CN=$HOST" ;; *) bad "mail2: IMAPS serves another certificate: $cn" ;; esac
# tls.sh configured a certificate of an own CA in Nginx, setup.sh found it there (nginx -T) and uses it instead of generating a self-signed one
check "mail2: certificate of the webserver (Nginx) used by Stalwart, not a self-signed one" sh -c "cmp -s $MDIR/certificate.pem /etc/egroupware-test-tls/cert.pem && cmp -s $MDIR/certificate.key /etc/egroupware-test-tls/key.pem"
check "mail2: IMAPS (993) certificate is verified by the CA of the webserver" sh -c "echo | openssl s_client -connect 127.0.0.1:993 -verify_hostname $HOST -CAfile /etc/egroupware-test-tls/ca.pem 2>&1 | grep -q 'Verify return code: 0'"
check "mail2: no certbot deploy hook for a certificate not from Let's Encrypt" sh -c "! test -e /etc/letsencrypt/renewal-hooks/deploy/egroupware-mail2"

# EGroupware side: mail account 1 of type Stalwart/JMAP with the service account, no database access for Stalwart
[ "$(dbroot "SELECT acc_imap_ssl FROM egw_ea_accounts WHERE acc_id=1")" = 6 ] && ok "mail2: mail account verifies the certificate (acc_imap_ssl 6, not self-signed)" || bad "mail2: acc_imap_ssl is not 6"
[ "$(dbroot "SELECT acc_name FROM egw_ea_accounts WHERE acc_id=1")" = "EGroupware Mail" ] && ok "mail2: mail account 'EGroupware Mail' created" || bad "mail2: mail account 'EGroupware Mail' missing"
# (mariadb batch output escapes the backslash of the class names)
ACC=$(dbroot "SELECT CONCAT(acc_imap_type,'|',acc_smtp_type,'|',acc_imap_host,'|',acc_imap_port,'|',acc_domain) FROM egw_ea_accounts WHERE acc_id=1")
[ "$ACC" = 'Imap\\Stalwart|Smtp\\Stalwart|'$HOST'|443|egroupware.local' ] \
	&& ok "mail2: account uses Imap\\Stalwart/Smtp\\Stalwart on $HOST:443, domain egroupware.local" || bad "mail2: account has wrong type/host: $ACC"
[ "$(dbroot "SELECT cred_username FROM egw_ea_credentials WHERE acc_id=1 AND cred_type=8")" = "$(envval STALWART_SERVICE_USER)" ] && ok "mail2: admin credentials of the account are the service account" || bad "mail2: admin credentials of the account are wrong"
[ "$(dbroot "SELECT CAST(FROM_BASE64(cred_password) AS CHAR) FROM egw_ea_credentials WHERE acc_id=1 AND cred_type=8")" = "$(envval STALWART_SERVICE_PASSWORD)" ] && ok "mail2: service account password in the account matches .env" || bad "mail2: service account password in the account differs from .env"
[ "$(dbroot "SELECT config_value FROM egw_config WHERE config_app='phpgwapi' AND config_name='mail_suffix'")" = egroupware.local ] && ok "mail2: mail_suffix is egroupware.local" || bad "mail2: mail_suffix is not egroupware.local"

# delivery: create the user like EGroupware's sync does (account with password via JMAP), SMTP -> Stalwart -> INBOX, IMAPS login, JMAP, blob on the host filesystem
SYSOP_PW=$(awk '/^EGroupware username: *sysop/{f=1;next} f&&/password:/{print $2;exit}' /var/lib/egroupware/egroupware-docker-install.log)
DID=$(jm "$ADMIN" '[["x:Domain/get",{"ids":null},"d"]]' | sed -n 's/.*"id":"\([^"]*\)".*/\1/p' | head -1)
res=$(jm "$ADMIN" "[[\"x:Account/set\",{\"create\":{\"u\":{\"@type\":\"User\",\"name\":\"sysop\",\"domainId\":\"$DID\",\"credentials\":{\"0\":{\"@type\":\"Password\",\"secret\":\"$SYSOP_PW\"}}}}},\"a\"]]")
echo "$res" | grep -q '"created"' && ok "mail2: account sysop@egroupware.local created via JMAP" || bad "mail2: could not create account sysop: ${res:0:300}"
SUBJ="egw-test-$RANDOM"
printf 'From: tester@example.net\r\nTo: sysop@egroupware.local\r\nSubject: %s\r\n\r\nhello\r\n' "$SUBJ" > /tmp/msg.txt
out=$(curl -sS -m 30 --mail-from tester@example.net --mail-rcpt sysop@egroupware.local -T /tmp/msg.txt smtp://127.0.0.1:25 2>&1); rc=$?
[ $rc = 0 ] && ok "mail2: Stalwart accepts a mail for sysop@egroupware.local on port 25" || bad "mail2: Stalwart rejected the mail (curl rc=$rc): ${out:0:200}"
out=$(curl -sSk -m 20 --user "sysop@egroupware.local:$SYSOP_PW" imaps://127.0.0.1:993/ 2>&1)
echo "$out" | grep -q INBOX && ok "mail2: IMAPS login of sysop works and lists INBOX" || bad "mail2: IMAPS login of sysop failed: ${out:0:200}"
curl -sk -m 20 --user "sysop@egroupware.local:wrong-$SYSOP_PW" imaps://127.0.0.1:993/ >/dev/null 2>&1 && bad "mail2: IMAPS login with wrong password was accepted" || ok "mail2: IMAPS login with wrong password is rejected"
# the mail is read the way EGroupware does it: JMAP as sysop (Email/query and Email/get)
UACC=$(curl -s -u "sysop@egroupware.local:$SYSOP_PW" https://$HOST/jmap/session | sed -n 's/.*"urn:ietf:params:jmap:mail":"\([^"]*\)".*/\1/p')
found=""
deadline=$((SECONDS+120))
until [ -n "$found" ] || [ $SECONDS -ge $deadline ]; do
	jm "sysop@egroupware.local:$SYSOP_PW" "[[\"Email/query\",{\"accountId\":\"$UACC\"},\"q\"],[\"Email/get\",{\"accountId\":\"$UACC\",\"#ids\":{\"resultOf\":\"q\",\"name\":\"Email/query\",\"path\":\"/ids\"},\"properties\":[\"subject\"]},\"g\"]]" | grep -q "\"subject\":\"$SUBJ\"" && found=1 || sleep 5
done
[ -n "$found" ] && ok "mail2: mail $SUBJ is found via JMAP in the mailbox of sysop" || bad "mail2: mail $SUBJ not found via JMAP in the mailbox of sysop | stalwart: $(docker logs --tail 8 egroupware-mail 2>&1 | tr '\n' ' ' | cut -c1-600)"
check "mail2: the mail is stored in the filesystem blob store $MDATA/blobs" sh -c "[ \$(find $MDATA/blobs -type f | wc -l) -gt 0 ]"

# CA of a private CA: the block of the override template, uncommented, replaces the CA bundle of the container with the one of the host,
# which includes the CA of tls.sh (Stalwart validates the certificates of https servers like EGroupware, eg. for its webhooks)
if [ -f /etc/ssl/certs/ca-certificates.crt ]; then HOSTBUNDLE=/etc/ssl/certs/ca-certificates.crt; else HOSTBUNDLE=/etc/pki/tls/certs/ca-bundle.crt; fi
CMP="docker compose"; docker help compose >/dev/null 2>&1 || CMP="docker-compose"
cp $MDIR/docker-compose.override.yml /tmp/mail2-override.bak
sed -i -e 's|^#    volumes:|    volumes:|' -e "s|^#      - $HOSTBUNDLE:|      - $HOSTBUNDLE:|" $MDIR/docker-compose.override.yml
check "mail2: override template: CA bundle block of the host can be uncommented" sh -c "grep -q '^      - $HOSTBUNDLE:/etc/ssl/certs/ca-certificates.crt:ro' $MDIR/docker-compose.override.yml"
(cd $MDIR && $CMP up -d >/dev/null 2>&1)
for i in $(seq 30); do curl -sf -o /dev/null https://$HOST/jmap/session && break; sleep 2; done
check "mail2: container uses the CA bundle of the host (private CA of the webserver trusted for outgoing https)" sh -c "docker exec egroupware-mail cat /etc/ssl/certs/ca-certificates.crt | cmp -s - $HOSTBUNDLE && docker exec egroupware-mail grep -c 'BEGIN CERTIFICATE' /etc/ssl/certs/ca-certificates.crt | grep -qE '^[0-9]+\$'"
check "mail2: Stalwart works with the host CA bundle (JMAP session via the webserver)" sh -c "[ \$(curl -s -o /dev/null -w '%{http_code}' https://$HOST/jmap/session) = 200 ]"
