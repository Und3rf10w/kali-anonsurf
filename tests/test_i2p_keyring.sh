#!/bin/bash
# Tests for installer.sh's verify_i2p_keyring: the pinned-fingerprint check
# that gates installation of the I2P archive key.
#
#   ./tests/test_i2p_keyring.sh
#
# The function is extracted from installer.sh (between its markers) and run as
# is, so this tests the shipped code rather than a copy. A real keyring with a
# known fingerprint stands in for the I2P one, which is not fetched here.
#
# Requirements: gpg.

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
INSTALLER="$ROOT/installer.sh"

failures=0
ok() { echo "ok   - $*"; }
no() {
	echo "FAIL - $*"
	failures=$((failures + 1))
}

command -v gpg >/dev/null 2>&1 || {
	echo "missing gpg"
	exit 1
}
[ -f "$INSTALLER" ] || {
	echo "missing $INSTALLER"
	exit 1
}

# Extract and define the real verify_i2p_keyring from installer.sh.
fn=$(sed -n '/^# >>> verify_i2p_keyring/,/^# <<< verify_i2p_keyring/p' "$INSTALLER")
[ -n "$fn" ] || {
	echo "could not extract verify_i2p_keyring from installer.sh"
	exit 1
}
eval "$fn"

# A real keyring with a stable, publicly known fingerprint.
SAMPLE=""
for cand in /usr/share/keyrings/ubuntu-archive-keyring.gpg \
	/usr/share/keyrings/debian-archive-keyring.gpg; do
	[ -f "$cand" ] && {
		SAMPLE="$cand"
		break
	}
done
if [ -z "$SAMPLE" ]; then
	echo "skip - no sample keyring available to test against"
	exit 0
fi

# The first key fingerprint actually present in the sample keyring.
GOOD_FPR=$(gpg --show-keys --with-colons --with-fingerprint "$SAMPLE" 2>/dev/null |
	awk -F: '$1 == "fpr" { print $10; exit }')
[ -n "$GOOD_FPR" ] || {
	echo "could not read a fingerprint from $SAMPLE"
	exit 1
}

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# 1. matching fingerprint -> accepted
if verify_i2p_keyring "$SAMPLE" "$GOOD_FPR" >/dev/null 2>&1; then
	ok "accepts a valid keyring whose fingerprint matches the pin"
else
	no "rejected a valid keyring with a matching fingerprint"
fi

# 2. wrong expected fingerprint -> refused
if verify_i2p_keyring "$SAMPLE" "0000000000000000000000000000000000000000" >/dev/null 2>&1; then
	no "accepted a keyring whose fingerprint did not match the pin"
else
	ok "refuses a keyring whose fingerprint does not match the pin"
fi

# 3. not an OpenPGP keyring at all -> refused
head -c 512 /dev/urandom >"$TMP/garbage"
if verify_i2p_keyring "$TMP/garbage" "$GOOD_FPR" >/dev/null 2>&1; then
	no "accepted a file that is not a valid OpenPGP keyring"
else
	ok "refuses a file that is not a valid OpenPGP keyring"
fi

# 4. empty file -> refused
: >"$TMP/empty"
if verify_i2p_keyring "$TMP/empty" "$GOOD_FPR" >/dev/null 2>&1; then
	no "accepted an empty file"
else
	ok "refuses an empty file"
fi

echo
if [ "$failures" -eq 0 ]; then
	echo "all assertions passed"
	exit 0
fi
echo "$failures assertion(s) failed"
exit 1
