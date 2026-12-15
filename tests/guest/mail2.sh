#!/bin/bash
# Install egroupware-mail2 (Stalwart container, integrated into EGroupware) after the egroupware-docker install, the way the package expects it:
# EGroupware first, secured with https and a certificate (here from an own CA, see tls.sh), then egroupware-mail2 with HTTP_HOST set.
# Runs as root inside the test machine, the checks are in verify-mail2.sh
# Env: TLS_HOST hostname (default egw.test)
set -euxo pipefail
H=${TLS_HOST:-egw.test}
export COMPOSE_PROGRESS=plain
cd "$(dirname "$0")"
# the default URL of Stalwart's web UI, set explicitly to test STALWART_WEBUI_URL of the setup (an internal URL is used the same way offline)
WEBUI_URL=https://github.com/stalwartlabs/webui/releases/download/v2/webui.zip

# 1. TLS with an own CA for $H
TLS_HOST=$H ./tls.sh

# 2. install the package: a not yet published package file (MAIL2_PKG of run-test.sh) or the published one
if command -v apt-get >/dev/null; then INSTALL="apt-get install -y"
elif command -v dnf >/dev/null; then INSTALL="dnf -y install"
else INSTALL="zypper -n install"; fi
# curl of RHEL distros does not speak imaps and smtp, which the checks use
[ "$INSTALL" != "dnf -y install" ] || dnf -y install --allowerasing curl libcurl-full
if ls /opt/mail2-pkg/* >/dev/null 2>&1; then
	HTTP_HOST=$H STALWART_WEBUI_URL=$WEBUI_URL STALWART_OFFLINE=1 $INSTALL /opt/mail2-pkg/*
else
	HTTP_HOST=$H STALWART_WEBUI_URL=$WEBUI_URL STALWART_OFFLINE=1 $INSTALL egroupware-mail2
fi

# 3. the postinst starts Stalwart, bootstraps it and creates the EGroupware mail account, wait for Stalwart behind the webserver
for i in $(seq 60); do
	[ "$(curl -s -o /dev/null -w '%{http_code}' https://$H/jmap/session)" = 200 ] && break
	sleep 5
done
curl -sf https://$H/jmap/session >/dev/null || echo "WARNING: Stalwart does not answer on https://$H/jmap/session, the checks will tell more"
# the postinst reloads PHP in the egroupware container (kill -s USR2) after changing the config in the DB, wait until EGroupware answers again
for i in $(seq 60); do
	[ "$(curl -s -o /dev/null -w '%{http_code}' https://$H/egroupware/login.php)" = 200 ] && break
	sleep 5
done
