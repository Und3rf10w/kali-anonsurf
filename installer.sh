#!/bin/bash

# Installer for kali-anonsurf.
#
# Installs the runtime dependencies, builds the .deb from the sources in this
# repository and installs it. I2P is optional: deb.i2p.net only publishes some
# suites, and guessing one from the distribution name installs packages built
# for a different base. The suite is therefore taken from /etc/os-release and
# validated against the repository before it is used.

set -u

if [ "$(id -u)" -ne 0 ]; then
	echo "This script must be ran as root"
	exit 1
fi

if ! command -v gpg >/dev/null 2>&1; then
	apt-get update
	apt-get install -y gnupg
fi

# Fingerprint of the I2P archive signing key, as published by the I2P project
# (https://i2p.net/en/docs/guides/installing-i2p-on-debian-and-ubuntu/ and
# https://github.com/i2p/i2p.website, step 4):
#   7840 E761 0F28 B904 7535  49D7 67EC E560 5BCF 1346
I2P_KEY_FPR="7840E7610F28B904753549D767ECE5605BCF1346"
I2P_KEYRING="/usr/share/keyrings/i2p-archive-keyring.gpg"

# >>> verify_i2p_keyring (exercised by tests/test_i2p_keyring.sh) >>>
# Succeed only when $1 is a valid OpenPGP keyring that contains a key whose
# fingerprint equals $2. A key that cannot be verified is never installed.
verify_i2p_keyring() {
	local file="$1" expected="$2" fprs
	command -v gpg >/dev/null 2>&1 || {
		echo "gpg is required to verify the I2P keyring" >&2
		return 1
	}
	fprs=$(gpg --show-keys --with-colons --with-fingerprint "$file" 2>/dev/null |
		awk -F: '$1 == "fpr" { print $10 }')
	if [ -z "$fprs" ]; then
		echo "The downloaded file is not a valid OpenPGP keyring (no key found)" >&2
		return 1
	fi
	if printf '%s\n' "$fprs" | grep -qx "$expected"; then
		return 0
	fi
	echo "I2P keyring fingerprint mismatch:" >&2
	echo "  expected: $expected" >&2
	printf '  found:    %s\n' "$fprs" >&2
	return 1
}
# <<< verify_i2p_keyring <<<

# Runtime dependencies of the package. socat signals NEWNYM to Tor; the
# conntrack tool is packaged as conntrack-tools on Debian and as conntrack on
# Ubuntu, so it is installed by capability instead of by name.
apt-get update
apt-get install -y secure-delete tor iptables socat
if ! command -v conntrack >/dev/null 2>&1; then
	apt-get install -y conntrack-tools 2>/dev/null || apt-get install -y conntrack 2>/dev/null ||
		echo "warning: install conntrack-tools or conntrack, otherwise connections opened before 'anonsurf start' keep bypassing Tor" >&2
fi

# --- I2P (optional) ---------------------------------------------------------
if [ -r /etc/os-release ]; then
	# shellcheck disable=SC1091
	. /etc/os-release
fi

# deb.i2p.net serves Debian and Ubuntu suites. Try the distribution's own
# codename first, then the Debian one, and accept the first suite that the
# repository actually publishes. Distributions that track another base
# (Ubuntu derived, Kali, Parrot) expose it through one of these variables.
i2p_suite_candidates() {
	[ -n "${UBUNTU_CODENAME:-}" ] && echo "$UBUNTU_CODENAME"
	[ -n "${VERSION_CODENAME:-}" ] && echo "$VERSION_CODENAME"
	[ -n "${DEBIAN_CODENAME:-}" ] && echo "$DEBIAN_CODENAME"
	# Some releases only expose the Debian suite through tzdata.
	[ -n "${ID:-}" ] &&
		dpkg --status tzdata 2>/dev/null | grep -m1 '^Provides:' | cut -d- -f2
	echo "sid"
}

I2P_SUITE=""
while read -r candidate; do
	[ -n "$candidate" ] || continue
	if curl -fsSL --max-time 20 "https://deb.i2p.net/dists/$candidate/Release" >/dev/null 2>&1; then
		I2P_SUITE=$candidate
		break
	fi
done <<EOF
$(i2p_suite_candidates)
EOF

rm -f /etc/apt/sources.list.d/i2p.list
# Never leave an unverified key where apt would trust it.
rm -f "$I2P_KEYRING"
if [ -n "$I2P_SUITE" ]; then
	i2p_tmpkey=$(mktemp)
	if ! curl -fsSL --max-time 30 -o "$i2p_tmpkey" https://i2p.net/i2p-archive-keyring.gpg; then
		echo "Failed to download the I2P archive keyring, skipping I2P" >&2
		I2P_SUITE=""
	elif ! verify_i2p_keyring "$i2p_tmpkey" "$I2P_KEY_FPR"; then
		echo "Refusing to install an unverified I2P keyring; skipping I2P" >&2
		I2P_SUITE=""
	else
		install -m 0644 "$i2p_tmpkey" "$I2P_KEYRING"
		echo "Verified and installed the I2P archive keyring ($I2P_KEY_FPR)"
	fi
	rm -f "$i2p_tmpkey"
fi

if [ -n "$I2P_SUITE" ]; then
	echo "deb [signed-by=$I2P_KEYRING] https://deb.i2p.net/ $I2P_SUITE main" \
		> /etc/apt/sources.list.d/i2p.list
	apt-get update
	apt-get install -y i2p
else
	echo "I2P repository is not configured for ID=${ID:-unknown} ${VERSION_CODENAME:-}; skipping I2P" >&2
	echo "Install it manually if you need 'anonsurf starti2p'." >&2
fi

# --- package ----------------------------------------------------------------
chmod 755 kali-anonsurf-deb-src/DEBIAN

if command -v fakeroot >/dev/null; then
	echo "fakeroot is available, using it to build the .deb package."
	fakeroot dpkg-deb -b kali-anonsurf-deb-src/ kali-anonsurf.deb
else
	echo "fakeroot is not available, building the .deb package without it."
	dpkg-deb -b kali-anonsurf-deb-src/ kali-anonsurf.deb
fi

if ! dpkg -i kali-anonsurf.deb; then
	# Only repair the dependency state of this package; do not let apt resolve
	# unrelated broken packages as a side effect of the install.
	apt-get install -y --fix-broken
	dpkg -i kali-anonsurf.deb
fi

if ! dpkg -l | grep -qw kali-anonsurf; then
	echo "The package 'kali-anonsurf' did not install successfully."
	exit 1
fi

exit 0
