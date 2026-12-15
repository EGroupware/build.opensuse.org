#!/bin/sh
# Set up egroupware-mail2 (Stalwart) of a new installation: certificate, .env, bootstrap of Stalwart via JMAP and integration into EGroupware.
# Called by the postinst of the Debian package (and %post of the RPM), can be re-run via "dpkg-reconfigure egroupware-mail2" (also repeats a setup, which did not complete).
#
# Environment: HTTP_HOST=<domain of EGroupware>, defaults to the fully qualified hostname
#              STALWART_WEBUI_URL=<url of an (internal) copy of the Stalwart webui.zip>, optional, STALWART_WEBUI_UPDATE_INTERVAL=<ms>, optional
#              STALWART_OFFLINE=1, optional: no DNS checks, spam filter and sender authentication for a Stalwart without internet
#              MAIL_DOMAIN=<initial mail domain>, defaults to egroupware.local
# Stalwart documentation: https://stalw.art/docs/configuration/recovery-mode/
ETC=/etc/egroupware-mail2
DATA=/var/lib/egroupware-mail2
SHARE=/usr/share/egroupware-mail2
API=http://127.0.0.1:8081
MAIL_DOMAIN=${MAIL_DOMAIN:-egroupware.local}

COMPOSE="docker compose"
docker help compose >/dev/null 2>&1 || COMPOSE="docker-compose"

cd $ETC || exit 1

# JMAP request with the given file as methodCalls, optional sed expressions in further arguments, output: response
# $1 file, $2 user:password, $3.. sed -e expressions to patch placeholders
jmap() {
	file=$1; auth=$2; shift 2
	calls=$(sed "$@" "$file")
	curl -sS --max-time 60 -u "$auth" -H 'Content-Type: application/json' "$API/jmap/" \
		-d "{\"using\":[\"urn:ietf:params:jmap:core\",\"urn:stalwart:jmap\"],\"methodCalls\":$calls}"
}

# wait until Stalwart answers on its HTTP port
wait_for_stalwart() {
	i=0
	until curl -sf --max-time 5 -o /dev/null $API/jmap/session; do
		i=$((i+1)); [ $i -lt 60 ] || { echo "Stalwart did not start in 60s, see: docker logs egroupware-mail" >&2; return 1; }
		sleep 1
	done
}

# Stalwart's web UI is served under /stalwart instead of /admin and /account, as /admin conflicts with other apps (eg. Rocket.Chat) on the same host
# (a single segment prefix, Stalwart needs a restart to use it), returns 0 if the prefix was changed, 1 if not (already set or failed)
# $1 user:password of an admin
set_url_prefix() {
	app=$(jmap /dev/stdin "$1" -e "s/^//" <<EOT
[["x:Application/get",{"ids":null},"a"]]
EOT
)
	case "$app" in *'"/stalwart":true'*) return 1 ;; esac
	id=$(echo "$app" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
	[ -n "$id" ] || { echo "Could not find the Stalwart web UI application: $app" >&2; return 1; }
	res=$(jmap /dev/stdin "$1" -e "s/^//" <<EOT
[["x:Application/set",{"update":{"$id":{"urlPrefix":{"/stalwart":true}}}},"a"]]
EOT
)
	case "$res" in *notUpdated*|*'"type":"error"'*|*'"status":'*) echo "Setting the Stalwart web UI prefix failed: $res" >&2; return 1 ;; esac
	return 0
}

# Stalwart downloads its web UI on the first start from GitHub, STALWART_WEBUI_URL (in the environment of the setup, eg. offline / air-gapped) uses
# an other (internal) URL of the webui.zip instead, STALWART_WEBUI_UPDATE_INTERVAL (milliseconds, default 100 years: never) is how often it is updated
# returns 0 if the URL was set, 1 if not (not requested or failed), needs a restart of Stalwart
# $1 user:password of an admin
set_webui_url() {
	[ -n "$STALWART_WEBUI_URL" ] || return 1
	case "$STALWART_WEBUI_URL$STALWART_WEBUI_UPDATE_INTERVAL" in
		*'"'*|*'\'*) echo "Invalid STALWART_WEBUI_URL or STALWART_WEBUI_UPDATE_INTERVAL, NOT setting the web UI URL!" >&2; return 1 ;;
	esac
	interval=${STALWART_WEBUI_UPDATE_INTERVAL:-3153600000000}
	case "$interval" in *[!0-9]*|'') echo "STALWART_WEBUI_UPDATE_INTERVAL must be a number of milliseconds, NOT setting the web UI URL!" >&2; return 1 ;; esac
	app=$(jmap /dev/stdin "$1" -e "s/^//" <<EOT
[["x:Application/get",{"ids":null},"a"]]
EOT
)
	id=$(echo "$app" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
	[ -n "$id" ] || { echo "Could not find the Stalwart web UI application: $app" >&2; return 1; }
	res=$(jmap /dev/stdin "$1" -e "s/^//" <<EOT
[["x:Application/set",{"update":{"$id":{"resourceUrl":"$STALWART_WEBUI_URL","autoUpdateInterval":$interval}}},"a"]]
EOT
)
	case "$res" in *notUpdated*|*'"type":"error"'*|*'"status":'*) echo "Setting the Stalwart web UI URL failed: $res" >&2; return 1 ;; esac
	return 0
}

# For a Stalwart serving only its own domain without internet (STALWART_OFFLINE=1 in the environment of the setup, eg. air-gapped): its checks that need
# DNS or the internet only cost time (every SMTP session waited 58s for DNS timeouts) and are pointless there: sender authentication (DKIM, SPF, DMARC,
# ARC, reverse DNS of the client), the EHLO host name check and the spam filter (which also downloads its rules from GitHub), needs a restart of Stalwart
# $1 user:password of an admin, returns 0 if the settings were applied
offline_settings() {
	[ -n "$STALWART_OFFLINE" ] && [ "$STALWART_OFFLINE" != 0 ] || return 1
	d='{"match":{},"else":"disable"}'
	res=$(jmap /dev/stdin "$1" -e "s/^//" <<EOT
[["x:SenderAuth/set",{"update":{"singleton":{"dkimVerify":$d,"spfEhloVerify":$d,"spfFromVerify":$d,"arcVerify":$d,"dmarcVerify":$d,"reverseIpVerify":$d}}},"a"],
 ["x:MtaStageEhlo/set",{"update":{"singleton":{"rejectNonFqdn":{"match":{},"else":"false"}}}},"b"],
 ["x:SpamSettings/set",{"update":{"singleton":{"enable":false}}},"c"]]
EOT
)
	case "$res" in *notUpdated*|*'"type":"error"'*|*'"status":'*) echo "Applying the offline settings failed: $res" >&2; return 1 ;; esac
	echo "STALWART_OFFLINE: sender authentication, EHLO FQDN check and spam filter are disabled (no DNS / internet needed)"
	return 0
}

# Stalwart 1.3 blocks IP addresses permanently after a few requests for unknown URLs (reason portScanning), and everything coming through the
# host (the webserver proxy for JMAP and the web UI, curl on the host) has the gateway of the Docker network as source address: one wrong URL
# would block the webserver and with it EGroupware's mail integration for everybody. So the subnets of the networks of the container are allowed
# (the allow list wins over the block list, both are only read on start of Stalwart), returns 0 if an entry was created
# $1 user:password of an admin
allow_docker_networks() {
	subnets=$(for n in $(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' egroupware-mail 2>/dev/null)
	do
		docker network inspect -f '{{range .IPAM.Config}}{{.Subnet}} {{end}}' "$n" 2>/dev/null
	done)
	[ -n "$subnets" ] || { echo "Could not find the Docker network of the Stalwart container, NOT allowing it in Stalwart!" >&2; return 1; }
	have=$(jmap /dev/stdin "$1" -e "s/^//" <<EOT
[["x:AllowedIp/get",{"ids":null},"a"]]
EOT
)
	create=; n=0
	for sub in $subnets
	do
		case "$have" in *"\"address\":\"$sub\""*) continue ;; esac
		n=$((n+1))
		create="$create${create:+,}\"s$n\":{\"address\":\"$sub\",\"reason\":\"egroupware-mail2: Docker network\"}"
	done
	[ -n "$create" ] || return 1
	res=$(jmap /dev/stdin "$1" -e "s/^//" <<EOT
[["x:AllowedIp/set",{"create":{$create}},"a"]]
EOT
)
	case "$res" in *notCreated*|*'"type":"error"'*|*'"status":'*) echo "Allowing the Docker network in Stalwart failed: $res" >&2; return 1 ;; esac
	return 0
}

# EGroupware (egroupware-docker) needs to be installed first, as we need its database to create the "EGroupware Mail" account
if ! { test -f /etc/egroupware-docker/.env && grep -q "'db_host' => 'db'" /var/lib/egroupware/header.inc.php 2>/dev/null; } && \
	! command -v mysql >/dev/null 2>&1
then
	echo "EGroupware is not (yet) installed, so egroupware-mail2 is NOT set up: install EGroupware (egroupware-docker) first," >&2
	echo "then a certificate, and as last run: HTTP_HOST=<your domain> dpkg-reconfigure egroupware-mail2" >&2
	exit 0
fi

if [ -z "$HTTP_HOST" ]
then
	HTTP_HOST=$(hostname -f 2>/dev/null || hostname)
	echo "NO HTTP_HOST environment variable specified, using $HTTP_HOST, set it and run 'dpkg-reconfigure egroupware-mail2' to change that!" >&2
fi

# a Stalwart hostname without a domain (eg. "ubuntu") is rejected by Stalwart ("Invalid server hostname"), so stop here with a clear message
case "$HTTP_HOST" in
	*.*) ;;
	*)
		echo "ERROR: '$HTTP_HOST' is NOT a fully qualified domain name, egroupware-mail2 is NOT set up!" >&2
		echo "Run: HTTP_HOST=<your fully qualified domain> dpkg-reconfigure egroupware-mail2" >&2
		exit 0 ;;
esac

# bootstrap never completed (eg. failed because of a wrong HTTP_HOST): do not reuse .env and self-signed certificate with a different host name
if [ ! -f $DATA/etc/config.json ]
then
	[ ! -f .env ] || grep -q "^STALWART_PUBLIC_URL=https://$HTTP_HOST\$" .env || rm -f .env
	[ ! -f certificate.pem ] || openssl x509 -in certificate.pem -noout -subject 2>/dev/null | grep -q "CN *= *$HTTP_HOST\$" || rm -f certificate.pem certificate.key
fi

# true if the certificate is self-signed (subject and issuer are the same)
is_selfsigned() {
	[ "$(openssl x509 -in "$1" -noout -subject_hash 2>/dev/null)" = "$(openssl x509 -in "$1" -noout -issuer_hash 2>/dev/null)" ]
}

# $1 certificate, $2 key: readable, valid for $HTTP_HOST, not expiring within a day and the key belongs to the certificate
cert_usable() {
	[ -r "$1" ] && [ -r "$2" ] || return 1
	openssl x509 -in "$1" -noout -checkhost "$HTTP_HOST" 2>/dev/null | grep -q 'does match' || return 1
	openssl x509 -in "$1" -noout -checkend 86400 >/dev/null 2>&1 || return 1
	[ "$(openssl x509 -in "$1" -noout -pubkey 2>/dev/null | openssl sha256)" = "$(openssl pkey -in "$2" -pubout 2>/dev/null | openssl sha256)" ]
}

# look for the certificate the host's webserver uses for $HTTP_HOST (usually from Let's Encrypt via certbot): sets CERT and KEY, returns 1 if none is found
# 1. Let's Encrypt (certbot), 2. the ssl_certificate and ssl_certificate_key of the active Nginx configuration
find_cert() {
	CERT=; KEY=
	cert_usable /etc/letsencrypt/live/$HTTP_HOST/fullchain.pem /etc/letsencrypt/live/$HTTP_HOST/privkey.pem && {
		CERT=/etc/letsencrypt/live/$HTTP_HOST/fullchain.pem; KEY=/etc/letsencrypt/live/$HTTP_HOST/privkey.pem; return 0
	}
	command -v nginx >/dev/null 2>&1 || return 1
	pairs=$(nginx -T 2>/dev/null | tr ';' '\n' | awk '
		/^[ \t]*ssl_certificate[ \t]/ { c=$2 }
		/^[ \t]*ssl_certificate_key[ \t]/ { k=$2; if (c != "") print c, k; c="" }')
	while read -r c k
	do
		# relative paths are relative to the Nginx prefix
		case "$c" in /*) ;; *) c=/etc/nginx/$c ;; esac
		case "$k" in /*) ;; *) k=/etc/nginx/$k ;; esac
		if cert_usable "$c" "$k"
		then
			CERT=$c; KEY=$k; return 0
		fi
	done <<EOT
$pairs
EOT
	return 1
}

# deploy hook of certbot: copy the renewed certificate for Stalwart and restart it, as Stalwart only reads the certificate on start
# $1 directory of the certbot lineage (/etc/letsencrypt/live/<name>)
install_certbot_hook() {
	[ -d /etc/letsencrypt ] || return 0
	mkdir -p /etc/letsencrypt/renewal-hooks/deploy
	cat <<EOT > /etc/letsencrypt/renewal-hooks/deploy/egroupware-mail2
#!/bin/sh
# generated by egroupware-mail2: use the renewed certificate in Stalwart and restart it
[ "\$RENEWED_LINEAGE" = "$1" ] || exit 0
cd $ETC || exit 0
cp "\$RENEWED_LINEAGE/fullchain.pem" certificate.pem
cp "\$RENEWED_LINEAGE/privkey.pem" certificate.key
chown root:2000 certificate.key
chmod 640 certificate.key
docker help compose >/dev/null 2>&1 && docker compose restart || docker-compose restart
EOT
	chmod 755 /etc/letsencrypt/renewal-hooks/deploy/egroupware-mail2
}

# use the certificate of the webserver, unless there is already a certificate, which is not our self-signed one (eg. replaced by the admin)
# without a (usable) certificate for $HTTP_HOST we fall back to a self-signed one, which the user can replace later
# (the container runs as uid 2000, so it needs to be able to read the key)
if [ ! -f certificate.pem ] || is_selfsigned certificate.pem
then
	if find_cert
	then
		echo "Using the certificate of the webserver for $HTTP_HOST: $CERT"
		cp "$CERT" certificate.pem
		( umask 077; cp "$KEY" certificate.key )
		case "$CERT" in
			/etc/letsencrypt/live/*/*) install_certbot_hook "$(dirname "$CERT")" ;;
			*) echo "Not a Let's Encrypt certificate: after renewing it copy it to $ETC/certificate.pem and .key and run 'cd $ETC; $COMPOSE restart'." >&2 ;;
		esac
	elif [ ! -f certificate.pem ]
	then
		echo "No usable certificate for $HTTP_HOST found (Let's Encrypt or in the Nginx configuration), generating a self-signed one, see README.md to replace it." >&2
		openssl req -x509 -newkey rsa:2048 -keyout certificate.key -out certificate.pem -days 3650 -nodes -subj "/CN=$HTTP_HOST"
	fi
fi
chown root:2000 certificate.key
chmod 640 certificate.key

# create docker-compose.override.yml from latest-docker-compose.override.yml
[ -f docker-compose.override.yml ] || cp latest-docker-compose.override.yml docker-compose.override.yml

# data, blob store and configuration of Stalwart, owned by the uid:gid 2000 of the image
mkdir -p $DATA/data $DATA/blobs $DATA/etc
chown -R 2000:2000 $DATA
chmod 750 $DATA

# credentials of the Stalwart admin used for the bootstrap (RECOVERY_ADMIN), and the service account used by EGroupware
if [ ! -f .env ]
then
	rpw=$(openssl rand -hex 16)
	spw=$(openssl rand -hex 16)
	umask 077
	cat <<EOT > .env
# generated by egroupware-mail2, DO NOT publish, contains credentials
STALWART_RECOVERY_ADMIN=admin:$rpw
STALWART_PUBLIC_URL=https://$HTTP_HOST
# service account of EGroupware (an administrator, also use it to login at https://$HTTP_HOST/stalwart/admin),
# used to sync accounts, aliases and groups into Stalwart (stored in the EGroupware mail account)
STALWART_SERVICE_USER=stalwart@$MAIL_DOMAIN
STALWART_SERVICE_PASSWORD=$spw
EOT
	chmod 600 .env
fi
. ./.env
RECOVERY=${STALWART_RECOVERY_ADMIN#admin:}

# some distros (eg. Ubuntu 20.04) remove dashes from names used in docker, we need to fix these to be able to access EGroupware network
[ "$(docker network ls|grep egroupware-docker_default|sed 's/ \+/ /g'|cut -d' ' -f2)" = "egroupware-docker_default" ] || {
	sed -e 's/^#\(networks:\)/\1/g' \
		-e 's/^#\(  egroupware-docker_default:\)/\1/g' \
		-e 's/^#\(  egroupwaredocker_default:\)/\1/g' \
		-e 's/^#\(    external:.*\)/\1/g' \
		-e 's/^#\(services:\)/\1/g' \
		-e 's/^#\(  mail:\)/\1/g' \
		-e 's/^#\(    networks:\)/\1/g' \
		-e 's/^#\(      - egroupwaredocker_default\)/\1/g' \
		-i docker-compose.override.yml
}

# start Stalwart, it comes up in bootstrap mode, if there is no configuration
# a failed pull (eg. offline / air-gapped, or the image comes from a private registry) is no problem, if the image is available locally,
# "up -d" fails, if it is not
$COMPOSE pull || echo "Pulling the Stalwart image failed, using the local one, if there is one." >&2
echo "y" | $COMPOSE up -d || { echo "Could not start the Stalwart container!" >&2; exit 0; }
wait_for_stalwart || exit 0

if [ ! -f $DATA/etc/config.json ]
then
	# bootstrap: domain, hostname and filesystem blob store, creates the permanent administrator and returns its password (only once!)
	res=$(jmap $SHARE/bootstrap.json "admin:$RECOVERY" -e "s|@DOMAIN@|$MAIL_DOMAIN|g" -e "s|@HOSTNAME@|$HTTP_HOST|g")
	apw=$(echo "$res" | sed -n 's/.*"secret":"\([^"]*\)".*/\1/p')
	if [ -z "$apw" ]
	then
		echo "Stalwart bootstrap failed: $res" >&2
		exit 0
	fi
	# the bootstrap admin is only used below to create the service account and then removed, one administrator (the service account) is enough
	BOOTSTRAP_ADMIN="admin@$MAIL_DOMAIN:$apw"
	# Stalwart needs a restart to leave bootstrap mode
	$COMPOSE restart
	wait_for_stalwart || exit 0
fi
# admin used to apply our settings: the one of this bootstrap or the service account
SERVICE="$STALWART_SERVICE_USER:$STALWART_SERVICE_PASSWORD"
ADMIN=${BOOTSTRAP_ADMIN:-$SERVICE}

# our settings: certificate and service account of EGroupware, in the format of a JMAP methodCalls array
domain_id=$(jmap /dev/stdin "$ADMIN" -e "s/^//" <<EOT | sed -n 's/.*"id":"\([^"]*\)".*/\1/p' | head -1
[["x:Domain/get",{"ids":null},"d"]]
EOT
)
if [ -z "$domain_id" ]
then
	echo "Could not find the Stalwart domain $MAIL_DOMAIN, NOT applying $ETC/jmap-setup.json!" >&2
	exit 0
fi
res=$(jmap $ETC/jmap-setup.json "$ADMIN" -e "s|@SERVICE_NAME@|${STALWART_SERVICE_USER%@*}|g" -e "s|@DOMAIN_ID@|$domain_id|g" -e "s|@SERVICE_PASSWORD@|$STALWART_SERVICE_PASSWORD|g")
case "$res" in
	*notCreated*|*'"type":"error"'*|*'"status":'*) echo "Applying $ETC/jmap-setup.json failed: $res" >&2; SETUP_FAILED=1 ;;
esac
# web UI under /stalwart instead of /admin and /account (nginx.conf proxies it)
set_url_prefix "$SERVICE" || true
set_webui_url "$SERVICE" || true
# never block the webserver (source: gateway of the Docker network) for requests to unknown URLs
allow_docker_networks "$SERVICE" || true
offline_settings "$SERVICE" || true
# remove the bootstrap admin, but only if the service account exists and works, and only in the run which created it
if [ -n "$BOOTSTRAP_ADMIN" -a -z "$SETUP_FAILED" ]
then
	list=$(jmap /dev/stdin "$SERVICE" -e "s/^//" <<EOT
[["x:Account/get",{"ids":null,"properties":["name"]},"a"]]
EOT
)
	admin_id=$(echo "$list" | grep -o '{[^{}]*"name":"admin"[^{}]*}' | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4)
	if [ -n "$admin_id" ] && echo "$list" | grep -q "\"name\":\"${STALWART_SERVICE_USER%@*}\""
	then
		res=$(jmap /dev/stdin "$SERVICE" -e "s/^//" <<EOT
[["x:Account/set",{"destroy":["$admin_id"]},"a"]]
EOT
)
		case "$res" in *'"destroyed":["'*) ;; *) echo "Could not remove the bootstrap admin: $res" >&2 ;; esac
	fi
fi
# the certificate and the url-prefix are only read on start
$COMPOSE restart

# MariaDB runs in a container (default since 20.1) or on the host
MYSQL=mysql
if test -f /etc/egroupware-docker/.env && grep -q "'db_host' => 'db'" /var/lib/egroupware/header.inc.php
then
	. /etc/egroupware-docker/.env
	MYSQL="docker exec -i egroupware-db mariadb -uroot -p$EGW_DB_ROOT_PW"
fi
# JMAP account of EGroupware: accessed via the webserver, which proxies /jmap into Stalwart (see /etc/nginx/app.d/egroupware-mail2.conf)
# acc_imap_ssl: 6=JMAP_HTTPS, +16=VERIFY_DISABLED if no certificate of the webserver was found (self-signed)
SSL=6
! is_selfsigned certificate.pem || SSL=22
if $MYSQL egroupware --execute "SELECT config_value FROM egw_config WHERE config_name='install_id'" >/dev/null
then
	spw64=$(printf '%s' "$STALWART_SERVICE_PASSWORD" | openssl base64 -A)
	cat <<EOT | $MYSQL --force egroupware || true
# overwrite mail-account created by setup with new "EGroupware Mail" account served by Stalwart
REPLACE INTO egw_ea_accounts (acc_id, acc_name, ident_id, acc_imap_host, acc_imap_ssl, acc_imap_port, acc_sieve_enabled, acc_sieve_host, acc_sieve_port, acc_sieve_ssl, acc_folder_sent, acc_folder_trash, acc_folder_draft, acc_folder_template, acc_folder_junk, acc_folder_archive, acc_smtp_host, acc_smtp_ssl, acc_smtp_port, acc_smtp_type, acc_imap_type, acc_imap_logintype, acc_domain, acc_user_editable, acc_modified, acc_modifier, acc_smtp_auth_session, acc_user_forward, acc_further_identities)
  VALUES (1,'EGroupware Mail',1,'$HTTP_HOST',$SSL,443,1,'$HTTP_HOST',443,$SSL,'Sent','Trash','Drafts','Templates','Junk','Archives','$HTTP_HOST',$SSL,443,'Smtp\\\\Stalwart','Imap\\\\Stalwart','email','$MAIL_DOMAIN',0,NOW(),5,1,1,1);
REPLACE INTO egw_ea_valid (acc_id, account_id)
  VALUES (1,0);
REPLACE INTO egw_ea_credentials (acc_id, cred_type, account_id, cred_username, cred_password, cred_pw_enc)
  VALUES (1,8,0,'$STALWART_SERVICE_USER','$spw64',0);
# set acc_domain from mail_suffix, if not localhost, otherwise set mail_suffix from acc_domain
UPDATE egw_ea_accounts JOIN egw_config ON config_name='mail_suffix' AND config_app='phpgwapi'
  SET acc_domain=config_value WHERE acc_id=1 AND config_value<>'localhost';
REPLACE INTO egw_config (config_app,config_name,config_value)
  SELECT 'phpgwapi','mail_suffix',acc_domain FROM egw_ea_accounts WHERE acc_id=1;
# this is an insert statement on purpose, to fail and keep current content / signature
INSERT IGNORE INTO egw_ea_identities (ident_id, acc_id, ident_realname, ident_email, ident_org, ident_signature, account_id, ident_name)
  VALUES (1,1,'','','','',0,NULL);
EOT
	# restart EGroupware to invalidate cache after updating config in DB
	docker exec egroupware kill -s USR2 1 2>/dev/null || true
else
	echo "Can NOT connect to the EGroupware database, you need to create the mail account (Stalwart/JMAP, host $HTTP_HOST, admin $STALWART_SERVICE_USER) in EGroupware's mail app manually" >&2
fi

cat <<EOT

egroupware-mail2 (Stalwart) set up:
  Web UI:       https://$HTTP_HOST/stalwart/
  Login:        $STALWART_SERVICE_USER (the service account, an administrator)
  Password:     in $ETC/.env (STALWART_SERVICE_PASSWORD), BACK THAT FILE UP
  HTTP_HOST:    $HTTP_HOST
  MAIL_DOMAIN:  $MAIL_DOMAIN (egroupware.local is only good for tests, set MAIL_DOMAIN before installing)
EOT
exit 0
