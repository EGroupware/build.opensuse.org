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
