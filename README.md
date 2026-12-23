# Xray VPS Kit

**English** · [Русский](README.ru.md)

[![CI](https://github.com/thejohnd0e/xray-vps-kit/actions/workflows/ci.yml/badge.svg?branch=master)](https://github.com/thejohnd0e/xray-vps-kit/actions/workflows/ci.yml) [![License: MIT](https://img.shields.io/github/license/thejohnd0e/xray-vps-kit)](LICENSE) ![Shell](https://img.shields.io/badge/shell-bash-4EAA25?logo=gnubash&logoColor=white) ![Platform](https://img.shields.io/badge/platform-Debian%20%7C%20Ubuntu-A81D33?logo=debian&logoColor=white) ![Protocol](https://img.shields.io/badge/protocol-VLESS%20%2B%20REALITY%20%2B%20Vision%20(TCP)-blue)

Xray-core (VLESS + REALITY + XTLS Vision) on TCP 443 and the `xray-client` command to
manage clients.

## Part of the VPS kit family

`xray-vps-kit` is one of several independent tools for the same workflow: evaluate a VPS first, then set up VPN/proxy services on it.

| Project | Purpose |
|---|---|
| [quality-vps-kit](https://github.com/thejohnd0e/quality-vps-kit) | read-only evaluation of a fresh VPS |
| **xray-vps-kit** (this repo) | VLESS/Reality server installer and client management |
| [awg-vps-kit](https://github.com/thejohnd0e/awg-vps-kit) | AmneziaWG server installer and client management |
| [hysteria-vps-kit](https://github.com/thejohnd0e/hysteria-vps-kit) | Hysteria2 server installer and client management |

The kits are independent: none of them modifies or requires the others.

## Related Projects

These projects complement each other: the kits set up the servers, and the proxy containers bring a
tunnel into your local network as a plain HTTP/SOCKS5 proxy.

- [awg-vps-kit](https://github.com/thejohnd0e/awg-vps-kit): one-shot **AmneziaWG (UDP)** server installer and
  client manager. An independent tool for the same job: use either kit, or both on one server (see
  "AWG or Xray?" below).
- [VLESS-to-HTTP](https://github.com/thejohnd0e/VLESS-to-HTTP): a Docker container that turns the `vless://`
  link printed by `xray-client show NAME` into an HTTP/SOCKS5 proxy, available as a prebuilt image.
- [AmneziaWG-to-Proxy](https://github.com/thejohnd0e/AmneziaWG-to-Proxy): the same idea for **AmneziaWG**, a
  container that turns your AmneziaWG client configs into an HTTP/SOCKS5 proxy with automatic config failover.

## Requirements

| | Minimum | Notes |
|---|---|---|
| OS | **Debian 12 or 13**, Ubuntu 22.04 / 24.04 / 26.04 | systemd and `apt` are required (CI tests Ubuntu 22.04/24.04 and Debian 12/13) |
| CPU | amd64 or arm64 | arm64 is supported by the pinned archive but not yet tested natively |
| Network | public IPv4, TCP port open | default TCP 443; open it in the provider's firewall too |
| Access | root | |

Before preflight, the installer automatically installs missing dependencies through `apt`
(`jq`, `curl`, `unzip`, `openssl`, `qrencode`, `iproute2`, `util-linux` and CA certificates).
It shows the missing package list, current stage and APT's native download/installation progress;
if the tools are already available, APT is skipped. If neither firewall inspection tool is
available, it installs `iptables`; this does not enable a firewall. Package installation uses
`--no-remove`, and uninstall retains system packages without running `autoremove`.
Testing installs (`--no-service --root DIR`) never install host packages.

## Install on a new server

Run it on the server as root, from any folder. `curl` is the only prerequisite; if it is missing,
run `apt-get update && apt-get install -y curl` first.

```bash
curl -fsSL https://raw.githubusercontent.com/thejohnd0e/xray-vps-kit/master/install.sh | bash -s -- --first-client user_01
```

The script installs `git` if needed, puts the kit in `/opt/xray-vps-kit-src` (fast-forwarding it if it
is already there) and continues from that copy with the options you passed. Without options it asks for
the port and SNI (press Enter for the defaults) and installs without a final confirmation. At the end it
prints the first client's URI and QR code; to see them again later run `xray-client show user_01`.
For automation add `--non-interactive`.

To install the code of a reviewed tag or commit instead of the newest `master`, set `XVK_REF`
(for any of the one-line commands): `... | XVK_REF=v0.1.8 bash -s -- ...`. On other Debian/Ubuntu
releases the OS check can be skipped with `XVK_ALLOW_UNSUPPORTED_OS=1`; nothing is tested there.
See also [SECURITY.md](SECURITY.md) and [CHANGELOG.md](CHANGELOG.md). A Russian summary is in
[README.ru.md](README.ru.md).

The installer also exposes the bundled core as `xray` through
`/usr/local/bin/xray`, a symlink to `/opt/xray-vps-kit/current/xray`.
Run `xray version` for the core version, or `xray-client version` for both kit and core versions.
The link follows updates and rollbacks; updating an older installation adds it automatically.
Uninstall removes the owned link (including with `--keep-config`); `--restore` recreates it.
An existing unrelated binary or a replaced command link is not overwritten.

**Update** (fetches the latest kit and applies it; changes nothing if nothing is newer):

```bash
curl -fsSL https://raw.githubusercontent.com/thejohnd0e/xray-vps-kit/master/update.sh | bash
```

Add `-s -- --check` after `bash` to only report (exit 0 = up to date, 10 = update available) or
`-s -- --rollback` to return to the previous version.

### Optional daily Xray-core auto-updates

This is **off by default**. To opt in, run as root:

```bash
curl -fsSL https://raw.githubusercontent.com/thejohnd0e/xray-vps-kit/master/auto-update.sh | bash -s -- enable
```

This installs a separate, self-contained worker and one owned file,
`/etc/cron.d/xray-vps-kit-auto-update`. It checks the official stable
[`XTLS/Xray-core` releases](https://github.com/XTLS/Xray-core/releases) every day at
**03:MM in the server's local time** (MM is a minute picked at random once, when the job is
created, so that servers do not all contact GitHub at the same moment) and installs only a
newer version, and only once that release is at least three days old, so that a regression
found right after publication does not reach every server at once. `run` skips that wait.
Enabling schedules
the job; it does not immediately update. If needed, enabling visibly installs prerequisites
and starts/enables the system cron service. Other cron jobs are not edited.

Manage the installed worker without the source checkout:

```bash
bash /opt/xray-vps-kit-auto-update/auto-update.sh status
bash /opt/xray-vps-kit-auto-update/auto-update.sh run
bash /opt/xray-vps-kit-auto-update/auto-update.sh disable
bash /opt/xray-vps-kit-auto-update/auto-update.sh enable
```

`run` explicitly checks/updates now, even while scheduling is disabled. `disable` removes
the owned cron entry but retains the worker and last result. Repeat the download/enable
one-liner to refresh the worker from this repository. If that refresh fails, the previously
installed worker and its scheduling mode are restored; when the new payload cannot be
removed, the old worker is kept and the failure is reported. The daily job itself neither
fetches kit scripts nor upgrades the kit.

Last-run reports are overwritten, not appended indefinitely:
`/var/lib/xray-vps-kit-auto-update/last-run.log` and `last-run.json` (root-only, no client
credentials). `status` shows enabled/disabled/paused mode and the last outcome.

**What this opts into:** releases are selected from official GitHub metadata rather than
waiting for this repository's reviewed pin. Both supported Linux assets must advertise
SHA256 digests; only your architecture's archive is downloaded. Hashes and release URLs
are checked, and the new core must accept the existing config before switching. These
checks trust official GitHub metadata/assets; they are not independent signatures or a
guarantee that a future release has no bugs. Missing metadata/digests, network errors or
incompatible archives/configs leave the running core unchanged. Ordinary activation
failure uses the existing snapshot rollback; local service health is not a live-traffic test.

Updating restarts Xray and can briefly interrupt connections. Keys, clients and settings
are preserved. Manual kit updates keep a newer verified installed core instead of
downgrading to the checkout pin; a supplied `--archive` must match that effective core lock.
A successful explicit `--rollback` pauses automatic updates until `enable` is run again,
so the next job cannot silently undo the rollback. Rollback restores only the immediately
retained matching bundle when available; later client mutations can invalidate it.

The current uninstaller removes the owned cron entry, worker and reports, including with
`--keep-config`. Restore does not re-enable scheduling. Do not edit owned worker/cron
files in place: changed resources are refused rather than overwritten or deleted.
Use current update/uninstall entrypoints; a historical checkout cannot clean resources
it did not know about. A leftover worker refuses to recreate a removed proxy runtime.

**Uninstall** (asks for confirmation; details in "Uninstall"):

```bash
curl -fsSL https://raw.githubusercontent.com/thejohnd0e/xray-vps-kit/master/uninstall.sh | bash
```

Add `-s -- --keep-config` to keep keys and clients.

Prefer to read the code first? Clone it and run the same scripts locally:

```bash
git clone https://github.com/thejohnd0e/xray-vps-kit.git && cd xray-vps-kit
./install.sh --first-client user_01     # likewise ./update.sh and ./uninstall.sh
```

| Option | Default | Meaning |
|---|---|---|
| `--port PORT` | `443` | TCP listen port |
| `--server-name DNS` | `github.com` | REALITY SNI (must support TLS 1.3 and h2) |
| `--target HOST:PORT` | `<SNI>:443` | REALITY target |
| `--first-client NAME` | `main-user` | first identity |
| `--no-first-client` | | do not create an identity |
| `--fp FP` | `chrome` | TLS fingerprint in the URI printed for the first client (same values as `xray-client --fp`; not stored) |
| `--endpoint ADDR` | auto (IPv4 HTTPS lookup) | IPv4, IPv6 (without brackets) or DNS name written into client URIs |
| `--ipv6` | off | also listen on IPv6 (one dual-stack socket on `::`) and open the IPv6 UFW rule |
| `--block-ru` | off | refuse Russian sites and addresses for all clients, see [Blocking Russian destinations](#blocking-russian-destinations) |
| `--restore` | | recreate the service from preserved config (after `uninstall --keep-config`) |
| `--archive FILE` | download | local Xray-core archive; the pinned SHA256 is still checked |
| `--non-interactive` | | use flags and defaults without questions |
| `--no-service --root DIR` | | testing only: write files into an empty directory, no systemd/firewall |

What the installer does:

1. downloads the pinned Xray-core archive and verifies its SHA256 before using it;
2. creates the `xray-vps-kit` system user and a systemd unit that runs without root,
   with only `CAP_NET_BIND_SERVICE`;
3. generates UUID, REALITY key pair and short id, and writes the server config;
4. if `ufw` is active, opens the TCP port with an owned rule (marked `xray-vps-kit-<id>`);
   it refuses to continue if other firewall rules would block the port in a way it cannot judge;
5. starts `xray-vps-kit.service` and prints the first client's URI and QR code.

If the provider has a cloud firewall / security group, open the TCP port there yourself: the
installer only manages the server's own UFW and cannot see the provider's. Without `ufw` it
opens nothing and only checks that no other local rule would block the port.

### Two different "443"s

- `--port` is the **local listen port** on your server, the one clients connect to.
- `--target` (default `<SNI>:443`) is the **remote site** that REALITY imitates; the server
  contacts it during the handshake. It is unrelated to your own port 443 and is checked
  (TLS 1.3, h2) before anything is installed. `--server-name` is the SNI clients present.

### Using your own domain as the SNI

Instead of a third-party site, REALITY can imitate your own site running on the same server, so the
SNI belongs to a domain that really points at this address. The kit does not set up the web server,
the certificate or DNS; you provide them:

1. Point an A record (and AAAA if you use IPv6) of your domain straight at the server. If the DNS is at
   Cloudflare, use "DNS only". If client profiles contain the domain as the address, the proxy would
   break them; with an IP address in the profiles they do not depend on the record, but a proxied
   record hides that the domain belongs to this server, which is the point of this setup.
2. Get a publicly trusted certificate, for example from Let's Encrypt. The DNS-01 challenge needs no open
   port. A Cloudflare Origin CA certificate is not publicly trusted, and the kit refuses it.
3. Run a web server with TLS 1.3 and HTTP/2 on loopback, on a port other than the Xray one. For nginx:

   ```nginx
   server {
       listen 127.0.0.1:8443 ssl http2;
       server_name vpn.example.com;
       ssl_certificate     /etc/letsencrypt/live/vpn.example.com/fullchain.pem;
       ssl_certificate_key /etc/letsencrypt/live/vpn.example.com/privkey.pem;
       ssl_protocols TLSv1.3;
       root /var/www/html;
   }
   ```

4. Switch the kit to it, then re-import the client profiles:

   ```bash
   xray-client sni vpn.example.com --target 127.0.0.1:8443
   ```

On a new server pass `--server-name` and `--target` to `install.sh` instead. Keep `--target` explicit:
the default would be `vpn.example.com:443`, which is Xray itself, and the kit refuses such a loop.
Keep Xray on port 443, where a visitor expects the site, and put real content there. Make sure the web
server reloads after each certificate renewal. A reload takes a moment: if `xray-client sni` reports a
failed TLS probe right after one, wait a few seconds and repeat.
`xray-client doctor --probe-target` shows the expiry date.
Your own domain does not help if the server's IP address itself is blocked.

### Restore and `--no-first-client`

`--no-first-client` installs with no identities; add them later with `xray-client add`.
`--restore` (after `uninstall.sh --keep-config`) recreates the service from the preserved
keys and clients; it does **not** create a new `main-user`, and the old profiles keep working.

## Layout on the server

| | |
|---|---|
| Config and state | `/etc/xray-vps-kit/{config.json,state.json,ownership.json}` |
| Snapshots for rollback | `/etc/xray-vps-kit/backups/` |
| Code and Xray-core | `/opt/xray-vps-kit/releases/<kit>-<core>-<digest>/`, `current` symlink |
| Service | `xray-vps-kit.service` |
| Launcher | `/usr/local/bin/xray-client` |

## Managing clients: `xray-client`

Run as root.

```bash
xray-client help                         # short help
xray-client add <name> [--fp FP]         # create a client, print its URI + QR code
xray-client list                         # clients
xray-client show <name> [--fp FP]        # print the URI + QR code of an existing client
xray-client export <name> --output FILE [--fp FP]  # URI only, to a new file with mode 0600
xray-client export <name> --output FILE --format singbox|clash  # sing-box outbound / Clash Meta proxy, mode 0600
xray-client list --json                  # client names as JSON (no secrets)
xray-client remove <name>                # revoke a client
xray-client doctor [--probe-target] [--probe-reality]  # health report (never prints keys, UUIDs or URIs)
xray-client ipv6 on|off                  # listen on IPv6 too (dual stack) or IPv4 only; restarts the service
xray-client endpoint ADDR                # change the address written into client profiles after a server IP change (IPv4, IPv6 or DNS name); restarts the service
xray-client sni DNS [--target HOST:PORT] # change REALITY SNI and target (probes TLS 1.3 + h2, restarts the service; re-import client profiles if SNI changes)
xray-client block-ru on|off|status       # refuse Russian sites and addresses (off by default); on and off restart the service
xray-client recover                      # undo a change cut short by a crash or power loss
xray-client version                      # kit and Xray-core versions
```

- Names: letters, digits, `_`, `-`, `@` and `.` (e.g. an email). One identity = one device is recommended.
- `add` and `remove` change the config atomically and **restart the service**, so every
  connected client drops for a moment and reconnects. On failure the previous config is
  restored. Concurrent `add`/`remove` commands wait for the kit lock (up to 60 seconds) and
  then apply in turn instead of failing on state changed by another command. Removing a
  client disconnects that device for good.
- Import the URI (or scan the QR code) in a VLESS + REALITY client. See
  "Client compatibility" for what has and has not been tested.
- `--fp` sets the TLS fingerprint written into the URI: `chrome` (default), `firefox`, `safari`,
  `ios`, `android`, `edge`, `random` or `randomized`. It is a client-side setting: the server
  accepts any of them, nothing is stored, and the option has to be given again on every `add`,
  `show` and `export`. Try `--fp firefox` if a client connects only part of the time. In one
  measurement from a home network to one tested server, a `chrome` profile connected in 4 of 20
  attempts and a `firefox` profile in 43 of 45: the larger `chrome` hello (it carries a
  post-quantum key share) was cut after its first TCP segment. Other servers and networks did not
  show this, so treat it as a workaround to try, not as a rule.

```bash
xray-client add phone --fp firefox       # new client: URI and QR with the firefox fingerprint
xray-client show phone --fp firefox      # the same profile later (the option is not stored)
```

## Blocking Russian destinations

The server has one address for both sides: clients connect to it, and sites see it as the visitor. If a
client device has no split routing, Russian sites and apps opened through the VPN learn that address and
may report it for blocking. `block-ru` makes the server refuse such connections. It is off by default.

```bash
xray-client block-ru on
xray-client block-ru status
xray-client block-ru allow-domain example.ru     # exception: this domain and its subdomains
xray-client block-ru allow-client phone          # exception: everything for this client
xray-client block-ru remove-domain example.ru
xray-client block-ru remove-client phone
xray-client block-ru off                         # the exceptions are kept for the next "on"
```

Every change restarts the service. On a new server `install.sh --block-ru` turns it on from the start.

What is refused: names in `.ru`, `.su`, `.рф` and the other Russian zones, the `category-ru` site list, and
every address that the `geoip:ru` list places in Russia, also when a foreign name leads to it. The lists
come with Xray-core and are updated together with it. To recognise a site when the client sends only an
address, Xray reads the name from the start of the connection (TLS, HTTP, QUIC); it is used only to choose
the route and is not logged.

A blocked site fails at once with a connection error. The server cannot show its own page instead: for an
HTTPS site it would need that site's certificate. So tell the users beforehand. While the block is on,
`xray-client add` and `show` print this text (in Russian and English) to send along with the profile, except for allowed clients:

> Russian sites and apps do not open through this VPN. This is intentional: it protects the server from
> being blocked. Turn on direct routing for Russia in the app, or turn the VPN off while using Russian
> banks, state services and shops.

Limits:

- It lowers the risk, it does not remove it. A Russian service on foreign hosting that is missing from the
  lists still sees the server, and an app can notice a VPN on the device without contacting the server.
- For a client without split routing, Russian banks, shops and state services stop opening. The proper
  fix is on the device: send `geoip:ru`, `geosite:category-ru` and the domains `ru`, `su`, `xn--p1ai`
  directly, past the proxy (the routing settings of the client app). Such a client is not affected by the block.
- A client that uses a Russian DNS server (for example Yandex DNS) through the tunnel loses name
  resolution completely: choose another DNS server there.
- Do not turn it on if the server itself is in Russia or is meant for reaching Russian sites from abroad.
- Write non-Latin domains in punycode (`xn--...`).
- If automatic core updates were enabled with an older kit, run `auto-update.sh enable` once more after
  updating the kit; `doctor` reminds about it.

## Service and diagnostics

```bash
systemctl status xray-vps-kit
journalctl -u xray-vps-kit -n 30 --no-pager   # if it does not start
xray-client doctor
```

A change (client add/remove, update) first writes a small journal and a snapshot of the previous
files. If the process is killed or the server loses power half way, the next change refuses to
continue before it has put that snapshot back; `xray-client recover` does the same on demand, and
`doctor` reports a pending journal. Rollback after an ordinary failure works as before.

`doctor` also prints `[note]` advisories that never count as failures: an unsynchronized clock, a
TCP congestion control other than bbr, the result of the last automatic update check, and, with
`--probe-target`, whether the REALITY target answers with TLS 1.3 from the server, whether its certificate
is valid for the SNI and when it expires (a warning under 10 days). With that option, a target that
leads back to this server's own listener is a `[FAIL]`.

`doctor` checks the server side only. It verifies the installed state, the ownership
manifest against the installed files, that the rendered config matches the installed state,
that the selected core accepts that config, that the service unit is installed and active,
and that the listening socket belongs to the service's own `MainPID` (another process on the
same port is reported as a failure). By default it is not a live traffic probe, and it ends with a fixed
note about `--fp`, because a path problem between a client and the server is not visible from
the server.

`doctor --probe-reality` adds a functional check: it starts a throwaway Xray client on loopback
(built from the first stored client, kept in a private temporary directory and removed
afterwards), connects to this server over REALITY and fetches `https://<server name>/` through
the tunnel; any HTTP answer counts. A failure is reported as `[FAIL]`. It needs `curl`, at least
one client and outbound access from the server; set `XVK_PROBE_URL` to fetch another URL.
Do that when the server name is your own domain and the server is behind NAT or the domain resolves to
a private address: the default URL can then fail although the tunnel works. The check proves the
listener, keys, `shortId`, flow and the server's outbound path, not the route from a client's network. Nothing secret is printed.

## IPv6

Xray turns the `0.0.0.0` wildcard into one dual-stack socket, so a host with working IPv6 already
accepts IPv6 clients on the same port (`ss` shows it as `*:443`). What the kit did not do was open
the IPv6 side of UFW, so clients on IPv6 were refused whenever UFW was active. `install.sh --ipv6`
(or `xray-client ipv6 on` on an installed kit, which restarts the service) makes the kit manage that:

- UFW: when the kit owns a rule, an IPv6 row with the same marker is added next to the IPv4 one
  (it needs `IPV6=yes` in `/etc/default/ufw`) and checked through `ip6tables`. `ipv6 off` and
  `uninstall` delete both rows, but only when every row still looks exactly as the kit wrote it.
- `doctor` checks that the service holds a wildcard socket for the port when the switch is on.
- The kit refuses to turn it on when IPv6 is missing or disabled in the kernel, or when
  `net.ipv6.bindv6only=1` (a `0.0.0.0` listener would then be IPv4-only).
- The client address is not guessed. Pass `--endpoint 2001:db8::1` (bracket-free) at install time to put an
  IPv6 address into the profiles, or use a DNS name with both A and AAAA records. URIs bracket the
  address automatically (the part after `@` becomes `[2001:db8::1]:443`); sing-box and Clash profiles carry it as-is.
- The private-network block list already covers IPv6 (`::1`, `fc00::/7`, `fe80::/10`, ...).
- Your provider's firewall is separate: allow the TCP port for IPv6 there too.

## Hiding the server from ping: `block-ping`

Some sites measure round-trip times to the server and to the client and flag the difference
as a tunnel (for example the "double-sided ping" check on 2ip.io). Dropping incoming ping on
the server removes that signal. It is only one of several signals (TCP timing and IP
reputation, for example), so it does not hide the server from every kind of detection.

```bash
block-ping on                  # drop incoming ping on the uplink, also after reboot
block-ping on --wan-if eth0    # choose the interface(s) yourself (comma separated)
block-ping status              # active or not, dropped packets
block-ping off                 # remove it completely
```

- `block-ping` is bundled and linked at `/usr/local/bin/block-ping` on install/update (and removed on
  `uninstall.sh`), while its firewall rules and unit remain independent of the Xray service:
  `uninstall.sh` does not turn off an active ping block (run `block-ping off` first).
- It works with or without ufw/firewalld: it uses its own nftables table (`inet block_ping`,
  input hook, priority -10) that runs before them and does not touch their rules. IPv4 and IPv6.
- Only echo requests are dropped; other ICMP (errors, path MTU, neighbour discovery) stays.
- Ping-based monitoring of the server will report it as down. It is off by default.
- Run it from a checkout (`sudo ./block-ping on`) or fetch it directly:
  `curl -fsSL https://raw.githubusercontent.com/thejohnd0e/xray-vps-kit/master/block-ping -o block-ping && sudo bash block-ping on`

## Updating

```bash
curl -fsSL https://raw.githubusercontent.com/thejohnd0e/xray-vps-kit/master/update.sh | bash -s -- --check      # report only
curl -fsSL https://raw.githubusercontent.com/thejohnd0e/xray-vps-kit/master/update.sh | bash                    # apply
curl -fsSL https://raw.githubusercontent.com/thejohnd0e/xray-vps-kit/master/update.sh | bash -s -- --rollback   # previous version
```

`--check` exits 0 when up to date and 10 when an update is available.

The one-liner fast-forwards `/opt/xray-vps-kit-src` to the latest `master` and applies that code,
so you are trusting what is on GitHub at that moment. To review first, `cd /opt/xray-vps-kit-src`,
`git pull`, read `git log -p`, then run `./update.sh` from there (or from your own clone).
The Xray-core version is the one pinned in `releases/xray.lock.json`, checked against its SHA256
before use. Keys and clients are kept. If the new version fails to start, the previous one is
restored automatically. `--rollback` returns to the previous version, but is refused once clients
were added or removed after the update (to avoid losing those changes).

## Uninstall

```bash
curl -fsSL https://raw.githubusercontent.com/thejohnd0e/xray-vps-kit/master/uninstall.sh | bash                      # asks for confirmation
curl -fsSL https://raw.githubusercontent.com/thejohnd0e/xray-vps-kit/master/uninstall.sh | bash -s -- --keep-config  # keep keys and clients
```

`--yes` skips the confirmation; `--keep-config` keeps keys and clients for a later `install.sh --restore`.
Removes the service, launcher, installed code, the owned firewall rule and (without `--keep-config`)
config, keys and backups. Anything it cannot prove it created is left alone, and the whole removal is
refused if installed files were modified. The `xray-vps-kit` user, installed apt packages and the
downloaded kit copy `/opt/xray-vps-kit-src` are left in place (`rm -rf /opt/xray-vps-kit-src` removes it).

`--purge-preserved` deletes what an earlier `--keep-config` kept (keys, client identities, backups);
it asks for confirmation, refuses while the kit is installed and cannot be undone.

If GitHub cannot be reached, the piped command above does not fail: it uses the copy of the same
code that was installed with the kit (add `--yes`, because stdin is the script itself).

## Privacy and secrets

- A client URI contains the client's UUID and the server's REALITY public key. Treat it as
  a password: anyone holding it can use your server.
- State, config and ownership files are root-only (mode 0600/0640); `export` creates its
  file with mode 0600 and refuses to overwrite.
- `xray-client doctor` never prints keys, UUIDs or URIs, so its output is safe to share.
- The service runs as the unprivileged `xray-vps-kit` user.

## Client compatibility

The URI is a standard `vless://` link with REALITY and Vision parameters. What has been
verified is separated here on purpose:

| Check | Result |
|---|---|
| URI parsed by an independent parser against the stored identity | passes |
| QR code decodes to exactly the same URI | passes |
| Real pinned Xray-core connects from an exported URI, reaches a test origin, and is refused after revocation | passes |
| v2rayN, v2rayNG, Streisand, Hiddify, Shadowrocket and other apps | **not tested**; check that your app supports VLESS + REALITY + `xtls-rprx-vision` |

There is no guarantee that every client works.

## AWG or Xray?

They solve different problems and are managed separately (no shared commands, no automatic
switching):

| | awg-vps-kit | xray-vps-kit |
|---|---|---|
| Transport | AmneziaWG over UDP | VLESS + REALITY + Vision over TCP |
| Typical reason to pick it | the network throttles inbound TCP from foreign hosting | UDP is blocked or filtered, or you need per-client URIs for common apps |
| Server port | UDP 443 | TCP 443 |

Both can run on one server. Measure your own path before choosing (for example with `iperf3`
over TCP and UDP): this project makes no speed claims.

## Coexistence with awg-vps-kit

The kit does not touch AmneziaWG files, units, nft tables, sysctl or UFW rules.
AWG on UDP 443 and Xray on TCP 443 do not conflict. This is tested with an AWG-named
fixture (files, UDP echo service, nft table, UFW rules) that stays byte-identical
through the whole install / update / rollback / uninstall cycle. A real AWG handshake
is not part of that test.

## What is not measured or verified

- Throughput, latency, RAM and disk use: not measured, so no minimums beyond the table above.
- Native arm64: only the pinned archive and rendering are checked, not a running service.
- Reachability from the internet and from physical client apps: not tested.
- Blocking resistance: no claim is made.

## Future CDN transport

Not implemented. A CDN-fronted mode would be a separate deployment; the design boundaries
are written down in [docs/transport-extension.md](docs/transport-extension.md).

## Development and testing

Pure Bash plus `jq`, no build step. Python 3 is used only by test helpers.

```bash
bash tests/run.sh --suite validation      # also: harness block-ping release render transaction install
                                          #       clients export-doctor update uninstall coexistence docs
sudo bash tests/run.sh --suite e2e        # real REALITY traffic; root + netns, use a disposable VM
bash tests/run.sh --suite docs            # README commands, flags, links, claims
shellcheck *.sh xray-client lib/*.sh tests/*.sh tests/helpers/*.sh
```

Real systemd / UFW / reboot lifecycle in a disposable guest (never a production host):

```bash
XVK_VM_PASSWORD=... bash tests/run-vm.sh --guest USER@HOST --case lifecycle-coexistence
bash tests/run-vm.sh --os debian-12|debian-13|ubuntu-22.04|ubuntu-24.04 --case all   # QEMU
```

CI runs ShellCheck and all sandbox suites plus the real-traffic e2e suite on Ubuntu 22.04 and 24.04 for every push.

## License

MIT, see `LICENSE`.
