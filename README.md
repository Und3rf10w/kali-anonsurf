# kali-anonstealth

ParrotSec's anonsurf and stealth, ported to work with Kali Linux.

## How to use this repo

This repo contains the sources of both the anonsurf and pandora packages from ParrotSec combined into one.

Anonsurf routes all outgoing TCP traffic through Tor using an iptables transparent proxy. Pandora overwrites the RAM when the system is shutting down.

This repo can be compiled into a deb package to correctly install it on a Kali system. The installer works on any Debian or Ubuntu based distribution (`kali-rolling` and Ubuntu `noble` are tested).

The easiest way to get this working is to just run the installer. See the installation section for further info.

## Usage

### anonsurf

```bash
Usage:
 anonsurf {start|stop|restart|change|status|myip}

 start - Start system-wide anonymous
          tunneling under TOR proxy through iptables
 stop - Remove the anonsurf firewall rules and return to clear navigation
 restart - Combines "stop" and "start" options
 change - Ask Tor for new circuits (SIGNAL NEWNYM). Tor rate-limits this to
          once every 10s; a quicker call is refused and exits non-zero.
 status - Show the Tor unit, firewall rules, DNS and forwarding state, then
          verify end-to-end that traffic really exits through Tor. Exits
          non-zero when the tunnel is not actually up.
 myip - Print the egress address (RISKY: it makes a request from the tunnel)
----[ I2P related features ]----
 starti2p - Start i2p services
 stopi2p - Stop i2p services
```

NOTE: DO NOT run this as `service anonsurf $COMMAND`. Run it as `anonsurf $COMMAND`.

### pandora

Pandora automatically overwrites the RAM when the system is shutting down. Pandora can also be ran manually:

```bash
pandora bomb
```

NOTE: This will clear the entire system cache, including active SSH tunnels or sessions.

## What `anonsurf start` changes on the host

Everything is reverted by `anonsurf stop`.

| Area | Change |
|---|---|
| Firewall | Rules live in the `ANONSURF_NAT` and `ANONSURF_OUT` chains only. No built-in chain is flushed, so UFW, Docker, libvirt and VPN rules keep working |
| TCP | Redirected to Tor's `TransPort` (9040), including `.onion` names mapped into `10.192.0.0/10` |
| DNS | Handled through `systemd-resolved`, `resolvconf` or `/etc/resolv.conf`, whichever the host uses, and set to `127.0.0.1` |
| UDP | Not redirected: Tor cannot carry it. Traffic to non-local destinations is rejected by `ANONSURF_OUT`, except DNS and DHCP |
| DHCP | Explicitly excluded from the redirect, so the lease keeps renewing |
| Forwarding | `ANONSURF_FWD` on the `FORWARD` chain rejects forwarded traffic (see below) |
| IPv6 | Disabled through `/etc/sysctl.d/98-kali-anonsurf.conf` and re-enabled on stop |
| Existing connections | Dropped with `conntrack -F`; a connection opened before `start` would otherwise keep using the real address |
| Long-lived apps | Browsers and other clients listed in `DANGEROUS_APPS` are terminated |

The Tor configuration is not replaced. The package installs `/etc/tor/torrc.d/50-anonsurf.conf` and adds `%include /etc/tor/torrc.d/*.conf` to `/etc/tor/torrc`, so bridges, pluggable transports, `ControlPort` and hidden services survive.

### Forwarded traffic (containers, VMs) — fail closed

The redirect lives in the `OUTPUT` chain, which only sees traffic originated by
the host itself. Containers, virtual machines and any other routed hosts pass
through the `FORWARD` chain instead, so they are **not** covered by the redirect.
Leaving `FORWARD` alone would let that traffic leave with its real source
address while `anonsurf start` claims the whole system is under Tor.

The deliberate decision is to **fail closed**: while anonsurf is active,
`ANONSURF_FWD` rejects all forwarded traffic, so containers and VMs lose
connectivity rather than silently de-anonymising themselves. Set
`ANONSURF_BLOCK_FORWARD=0` in `/etc/default/anonsurf` to allow forwarding again,
in which case **containers and VMs are NOT anonymised**. `anonsurf status`
reports whether forwarding is blocked.

### LAN exemption

`TOR_EXCLUDE` lists destinations that are routed around Tor (your LAN). Those
hosts therefore **see your real address**, and traffic to those destinations is
**not tunnelled**. Every `TOR_EXCLUDE` entry is validated on start and must fall
inside a private (RFC1918), loopback or link-local range
(`ANONSURF_ALLOWED_EXCLUDES`); a public range is refused and the tunnel will not
start, because excluding one would route it straight around Tor and leak your
address.

## Requirements and limitations

- `conntrack-tools` (Debian) or `conntrack` (Ubuntu) is needed to drop pre-existing connections. Without it, `anonsurf start` warns and open connections keep bypassing Tor.
- `socat` (or a `-U` capable netcat such as `netcat-openbsd` or `ncat`) is needed by `anonsurf change` and `anonsurf status` to talk to the Tor control socket. Tor must expose a `ControlSocket`/`ControlPort` with cookie authentication (the distribution's `tor@default` does).
- `curl` is used by `anonsurf status` (end-to-end check) and `anonsurf myip`.
- Stop `systemd-timesyncd` before `start`. NTP uses UDP and is therefore rejected, and Tor refuses a consensus document when the clock drifts too far.
- A transparent proxy is not an anonymity system. All applications share the Tor circuits selected for their destinations, which links their traffic. Use Tor Browser for browsing, and `torsocks` for individual commands, when unlinkability matters.
- Exit nodes are frequently blocked. Expect captchas and geo-blocked sites.

## Overrides

`/etc/default/anonsurf` is sourced on start (an example is installed):

```bash
# UID Tor runs as.
TOR_UID=debian-tor
# Destinations that are never routed through Tor. Each entry must be inside a
# private, loopback or link-local range or the tunnel refuses to start.
TOR_EXCLUDE="192.168.0.0/16 172.16.0.0/12 10.0.0.0/8"
# Ranges a TOR_EXCLUDE entry is allowed to fall inside (never public).
ANONSURF_ALLOWED_EXCLUDES="10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 127.0.0.0/8 169.254.0.0/16"
# Set to 0 to keep applications running on start/stop.
ANONSURF_KILL_APPS=1
# Set to 0 to keep pre-existing connections (they bypass Tor).
ANONSURF_FLUSH_CONNTRACK=1
# Set to 0 to allow forwarded traffic; containers and VMs will NOT be anonymised.
ANONSURF_BLOCK_FORWARD=1
```

## Installation

This package comes with an installer that makes things extremely easy:

```bash
./installer.sh
```

Once the installer is complete, you will be able to use both the anonsurf and pandora modules. I2P is optional: the installer adds the I2P repository only for the suite it actually publishes for your distribution, and skips the installation otherwise. Install `i2p` manually if you need `anonsurf starti2p`.

The I2P archive key is verified before it is trusted: the downloaded keyring is checked against the pinned fingerprint `7840E7610F28B904753549D767ECE5605BCF1346` (published by the I2P project) with `gpg --show-keys`. If the fingerprint does not match, the download fails or the file is not a valid keyring, the key is not installed and the I2P apt source is left unconfigured.

## Tests

```bash
sudo unshare -rn ./tests/test_firewall.sh   # firewall rules and cleanup, in a throwaway namespace
./tests/test_newnym.sh                       # Tor control-port paths (NEWNYM, GETINFO) against a mock
./tests/test_i2p_keyring.sh                  # installer keyring fingerprint verification
sudo docker run --rm -v "$PWD:/src" -w /src ubuntu:24.04 ./tests/test_package.sh
```
