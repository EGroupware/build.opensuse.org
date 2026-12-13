Name: egroupware-mail2
Version: 1.1.20261214
Release:
Summary: EGroupware Mail: Stalwart in a container, integrated into EGroupware
Group: Web/Database
License: MIT
URL: https://github.com/EGroupware/egroupware/wiki/EGroupwareMail
Vendor: EGroupware GmbH, https://www.egroupware.org/
Packager: Ralf Becker <rb@egroupware.org>

# create with: COPYFILE_DISABLE=1 tar --no-xattrs --no-mac-metadata -czf egroupware-mail2-1.1.20261214.tar.gz egroupware-mail2
Source: %{name}-%{version}.tar.gz

# some defines in case we want to build it for an other distro
%define etc_dir /etc/egroupware-mail2
%define share_dir /usr/share/egroupware-mail2
%define data_dir /var/lib/egroupware-mail2

%if 0%{?suse_version}
# disable post build checks: https://en.opensuse.org/openSUSE:Packaging_checks
BuildRequires:	-post-build-checks
%endif

# only configuration files and scripts
Buildarch: noarch
AutoReqProv: no

# same mail-server role as egroupware-mail (Dovecot and Postfix), only one of them can be installed
Conflicts: egroupware-mail

# egroupware-docker brings docker and the web server, EGroupware runs in its containers and its MariaDB is used to create the mail account
Requires: egroupware-docker >= 26.1
Requires: (docker-compose-plugin or docker-compose >= 1.10.0)
# a self-signed certificate is generated with openssl, Stalwart is set up via JMAP with curl
Requires: openssl
Requires: curl

%description
This package uses Docker and docker compose to run Stalwart (IMAP, JMAP, SMTP,
Sieve) in a container (stalwartlabs/stalwart:v1-alpine) as mail-server for an
EGroupware installation. Accounts, mail addresses and groups are synced from
EGroupware into Stalwart via JMAP, it does not use the EGroupware database.
It conflicts with egroupware-mail, which uses Dovecot and Postfix.
Set HTTP_HOST (fully qualified domain of EGroupware) and MAIL_DOMAIN
(initial mail domain) before installing, see README.md.

%prep
%setup -n %{name}

%build

%install
mkdir -p $RPM_BUILD_ROOT%{etc_dir}
mkdir -p $RPM_BUILD_ROOT%{share_dir}
install -m 644 docker-compose.yml $RPM_BUILD_ROOT%{etc_dir}/
install -m 644 docker-compose.override.yml $RPM_BUILD_ROOT%{etc_dir}/latest-docker-compose.override.yml
install -m 644 nginx.conf $RPM_BUILD_ROOT%{etc_dir}/
install -m 644 jmap-setup.json $RPM_BUILD_ROOT%{etc_dir}/
install -m 755 setup.sh $RPM_BUILD_ROOT%{share_dir}/
install -m 644 bootstrap.json $RPM_BUILD_ROOT%{share_dir}/
mkdir -p $RPM_BUILD_ROOT%{data_dir}
# created by setup.sh in %post
touch $RPM_BUILD_ROOT%{etc_dir}/.env
touch $RPM_BUILD_ROOT%{etc_dir}/certificate.pem
touch $RPM_BUILD_ROOT%{etc_dir}/certificate.key
touch $RPM_BUILD_ROOT%{etc_dir}/docker-compose.override.yml

%post
# prefer the docker compose (v2) plugin, only fall back to the old docker-compose script (does not exist on eg. Rocky 10)
COMPOSE="docker compose"
docker help compose >/dev/null 2>&1 || COMPOSE="docker-compose"
cd %{etc_dir}

# %%attr(750,2000,2000) can NOT be used for the data dir: rpm only resolves names, so the numeric ids fall back to root:root
# and Stalwart (uid:gid 2000 of the image, no such user on the host) could not access it
chown 2000:2000 %{data_dir}
chmod 750 %{data_dir}

# $1 is 1 for an initial install, 2 for an update
# (a missing .env or config.json of Stalwart means the setup never completed, so it is repeated, eg. via "HTTP_HOST=<domain> rpm --reinstall ...")
if [ "$1" = 1 ] || [ ! -f %{etc_dir}/.env ] || [ ! -f %{data_dir}/etc/config.json ]
then
	# new install: certificate, .env, bootstrap of Stalwart and integration into EGroupware (does NOT fail the package installation)
	%{share_dir}/setup.sh || true
else
	# update: (re-)start our container (do NOT fail package installation on error, as this leaves package in a wired state!)
	# a failed pull (eg. offline) must not prevent starting with the local image
	$COMPOSE pull || true
	echo "y" | $COMPOSE up -d || true
fi

# Set up Nginx and reload it: include our proxy in the EGroupware server block
if [ -d /etc/nginx -a -x /usr/sbin/nginx ]
then
	if [ "$1" = 1 ]
	then
		[ -d /etc/nginx/app.d ] || mkdir /etc/nginx/app.d
		ln -fs ../../egroupware-mail2/nginx.conf /etc/nginx/app.d/egroupware-mail2.conf
	fi
	nginx -s reload || true
fi
true

%preun
COMPOSE="docker compose"
docker help compose >/dev/null 2>&1 || COMPOSE="docker-compose"

case "$1" in
  0)# This is an un-installation: stop and remove the container, mail data in %{data_dir} is kept.
	cd %{etc_dir}
	$COMPOSE stop || true
	$COMPOSE rm -f || true
	# remove our proxy from the webserver
	if [ -L /etc/nginx/app.d/egroupware-mail2.conf ]
	then
		rm -f /etc/nginx/app.d/egroupware-mail2.conf
		nginx -s reload || true
	fi
	# remove our certbot deploy hook
	rm -f /etc/letsencrypt/renewal-hooks/deploy/egroupware-mail2
	;;

  1)# This is an upgrade.
	# Do nothing.
	:
	;;
esac
true

%files
%defattr(-,root,root)
%doc README.md
%dir %{etc_dir}
%config(noreplace) %{etc_dir}/docker-compose.yml
%config(noreplace) %{etc_dir}/nginx.conf
%config(noreplace) %{etc_dir}/jmap-setup.json
%{etc_dir}/latest-docker-compose.override.yml
%ghost %config(noreplace) %{etc_dir}/docker-compose.override.yml
%ghost %attr(600,root,root) %{etc_dir}/.env
%ghost %attr(600,root,root) %{etc_dir}/certificate.key
%ghost %{etc_dir}/certificate.pem
%dir %{share_dir}
%{share_dir}/setup.sh
%{share_dir}/bootstrap.json
%dir %{data_dir}
