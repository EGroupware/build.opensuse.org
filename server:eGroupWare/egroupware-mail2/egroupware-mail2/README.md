# egroupware-mail2: Stalwart as mail-server for EGroupware

## Installation

Set the domain of your EGroupware and the initial mail domain **before** installing the package:

    HTTP_HOST=egroupware.example.org MAIL_DOMAIN=example.org apt install egroupware-mail2

* `HTTP_HOST` is the fully qualified domain name of EGroupware (default: `hostname -f`), it is also the hostname of the mail-server.
* `MAIL_DOMAIN` is the initial mail domain (default: `egroupware.local`, which is only good for tests).

A failed or incomplete setup can be repeated with `HTTP_HOST=... MAIL_DOMAIN=... dpkg-reconfigure egroupware-mail2`.

## Administration

* Web UI: `https://<HTTP_HOST>/stalwart/`
* Login: the service account `stalwart@<MAIL_DOMAIN>`, its password is in `/etc/egroupware-mail2/.env` (`STALWART_SERVICE_PASSWORD`), **back that file up**.
* `STALWART_RECOVERY_ADMIN` in the same file is a break-glass login.

## Accounts and addresses

EGroupware syncs its accounts, aliases and groups into Stalwart, Stalwart does not use the EGroupware database.

* The primary Stalwart account of each EGroupware user is `<account_lid>@<MAIL_DOMAIN>`, where the domain is the one of the EGroupware mail account.
* Addresses of a user in other domains become aliases of that account.
* A further domain has to exist in Stalwart first (web UI or `x:Domain/set` via JMAP), before addresses in it can be used.
* Only synced addresses are accepted by Stalwart: mail to an address unknown to EGroupware is rejected with 550,
  mail to a synced alias is delivered (inbound and outbound mail with an alias was tested).

## Certificate
Stalwart uses the certificate of the webserver for IMAPS, POP3S, SMTPS and Sieve, so mail clients trust it:
`setup.sh` looks for a certificate valid for `HTTP_HOST` in `/etc/letsencrypt/live/<HTTP_HOST>/` and then in the `ssl_certificate` lines of the active
Nginx configuration (`nginx -T`) and copies it (and its key) to `/etc/egroupware-mail2/certificate.pem` and `certificate.key`.
If it is a Let's Encrypt certificate, a deploy hook `/etc/letsencrypt/renewal-hooks/deploy/egroupware-mail2` is installed, which copies the renewed
certificate and restarts Stalwart (Stalwart only reads the certificate on start). The hook is removed when the package is removed.

If no usable certificate is found (obtain it first, eg. with certbot, then run `HTTP_HOST=<domain> dpkg-reconfigure egroupware-mail2`, or for RPM
`rpm --reinstall`) a self-signed one is generated and the EGroupware mail account does not verify it. A certificate, which is not self-signed, is never replaced by `setup.sh`.
For a certificate not from Let's Encrypt copy the renewed files to `/etc/egroupware-mail2/certificate.pem` / `.key` (key `root:2000`, mode 640)
and run `cd /etc/egroupware-mail2; docker compose restart`.

## Private CA
Stalwart validates the certificate of every https server it talks to, eg. EGroupware for its webhooks, it does NOT ignore invalid certificates.
If the certificate of EGroupware is issued by a private CA (not a public one like Let's Encrypt), install that CA on the host (`update-ca-certificates`
resp. `update-ca-trust`) and replace the CA bundle of the container with the one of the host: uncomment the `volumes:` and the line of your distribution
in `/etc/egroupware-mail2/docker-compose.override.yml` (it is prepared there, add the line to an existing `volumes:` of the `mail:` service instead of a second one),
then run `cd /etc/egroupware-mail2; docker compose up -d`. Do not mount a single CA certificate instead, the bundle contains the public CAs too.

## Blocked IP addresses
Stalwart 1.3 blocks IP addresses permanently after a few requests for unknown URLs (reason `portScanning`). The webserver proxy reaches Stalwart with the
gateway of the Docker network as source address, so `setup.sh` allows the subnets of the container's Docker networks (`x:AllowedIp` object, via JMAP or the web UI). To add this to an existing installation, repeat the setup: `HTTP_HOST=... dpkg-reconfigure egroupware-mail2`.

## Offline / air-gapped installation
* A failed `docker compose pull` is ignored, if the image is available locally: load it (`docker load`) or use an internal registry with
  `image: <registry>/stalwartlabs/stalwart:v1-alpine` in the `mail:` service of `/etc/egroupware-mail2/docker-compose.override.yml`
  and repeat the setup with `HTTP_HOST=... dpkg-reconfigure egroupware-mail2`.
* Stalwart downloads its web UI from GitHub on the first start. Offline set `STALWART_WEBUI_URL=<internal url of webui.zip>` in the environment of the setup,
  eg. `STALWART_WEBUI_URL=https://intranet.example.org/webui.zip HTTP_HOST=... dpkg-reconfigure egroupware-mail2`.
  `STALWART_WEBUI_UPDATE_INTERVAL` (milliseconds, default 3153600000000 = never) sets how often it is updated.
* A Stalwart serving only its own domain without internet access does not need sender authentication (DKIM, SPF, DMARC, ARC, reverse DNS), the EHLO host name check
  and the spam filter, they only cost time (every SMTP session waited 58s for DNS timeouts). `STALWART_OFFLINE=1` in the environment of the setup
  disables them: `STALWART_OFFLINE=1 HTTP_HOST=... dpkg-reconfigure egroupware-mail2`. It is NOT meant for a server receiving mail from the internet.
