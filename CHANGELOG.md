# Changelog

## 0.1.6

- Fixed: `update.sh` and `uninstall.sh` refused with "Foreign or changed block-ping command" on servers where `block-ping` had been copied or linked by hand, as the README before 0.1.5 suggested. Published copies and links into the kit clone are now replaced by the managed link; unknown files are still refused.
- `xray-client sni` refuses a target that leads back to the kit's own listener (for example your own domain without `--target`), which would make REALITY connect to itself.
- `xray-client doctor --probe-target` also reports the target certificate's validity and expiry, and fails on such a loop.
- README: using your own domain and a local web server as the REALITY target.

## 0.1.5

- `xray-client endpoint ADDR` changes the address written into client profiles after the server IP changes, through the normal transaction (state, ownership manifest and `doctor` stay consistent; no hand-editing of `state.json`). The server config is unchanged; the service restarts.
- `xray-client sni DNS [--target HOST:PORT]` changes the REALITY SNI and target after probing TLS 1.3 and h2, through the normal transaction; the service restarts and clients must re-import profiles when SNI changes.
- `block-ping` is bundled and exposed at `/usr/local/bin/block-ping` as an owned symlink alongside `/usr/local/bin/xray` (installed, updated, rolled back and removed on uninstall; active `block-ping` rules/unit remain independent).
- Ubuntu 26.04 LTS added to the supported platform list.
- Debian 12/13 CI job is now a required check.

## 0.1.4

- Pinned Xray-core moves from v26.10.31 to v26.11.9.

## 0.1.3

- Pinned Xray-core moves from v26.10.21 to v26.10.31.

## 0.1.2

- IPv6: `install.sh --ipv6` and `xray-client ipv6 on|off` manage the UFW IPv6 row (owned with the IPv4 one) and a doctor check; IPv6 endpoints in URIs are bracketed.
- `xray-client doctor --probe-reality`: functional REALITY check through a throwaway local client.

## 0.1.1

- Service unit: restarts after any exit without a start limit; extra systemd sandboxing.
- `block-ping`: the uplink is detected again at every start and reload, `systemctl reload nftables`
  no longer erases the rule, new test suite.
- Automatic core updates: per-server cron minute, a release must be at least three days old
  before a scheduled run installs it.
- UFW: append the allow rule when `ufw insert 1` is refused.
- Crash recovery: a journal and `xray-client recover` undo a change cut short by a crash or
  power loss; `doctor` reports a pending journal.
- `uninstall.sh` works without GitHub (uses the installed copy); `--purge-preserved`.
- Bootstrap: `XVK_REF` pins a tag or commit, `XVK_ALLOW_UNSUPPORTED_OS=1` for derivatives; the
  bootstrap block is generated from `tools/bootstrap.block.in`.
- Weekly workflow proposes new Xray-core pins as pull requests; Dependabot for Actions;
  advisory Debian CI job; `SECURITY.md`; Russian README.
- `xray-client export --format singbox|clash`, `list --json`, `doctor` advisories and `--probe-target`.
- Failed worker refresh restores the exact previous payload, candidate bundles are not deleted
  while selected, `doctor` verifies ownership and listener ownership, client mutations are
  serialized, installed workers are recognised under relative and symlinked invocation.

## 0.1.0

- First public version: VLESS + REALITY server with `xray-client`, pinned Xray-core, transactional
  updates, owned-resource uninstall, optional automatic core updates, `block-ping`.
