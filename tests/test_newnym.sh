#!/bin/bash
# Tests for the Tor control-port code paths used by "anonsurf change" (NEWNYM)
# and "anonsurf status" (GETINFO), without a running Tor.
#
# The control protocol is a line protocol over a socket, so tests/tor_control_mock.py
# stands in for Tor. TOR_CONTROL_SOCKET and TOR_CONTROL_COOKIE are pointed at the
# mock; the init script reads both from the environment.
#
#   ./tests/test_newnym.sh
#
# Requirements: python3 and socat or a -U capable netcat (netcat-openbsd / ncat).

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
INITD="$ROOT/kali-anonsurf-deb-src/etc/init.d/anonsurf"
MOCK="$ROOT/tests/tor_control_mock.py"

failures=0
ok() { echo "ok   - $*"; }
no() {
	echo "FAIL - $*"
	failures=$((failures + 1))
}

command -v python3 >/dev/null 2>&1 || {
	echo "missing python3"
	exit 1
}
if ! command -v socat >/dev/null 2>&1 && ! command -v ncat >/dev/null 2>&1 &&
	! command -v nc >/dev/null 2>&1; then
	echo "missing a control-socket client (socat, ncat or nc)"
	exit 1
fi
[ -f "$INITD" ] || {
	echo "missing $INITD"
	exit 1
}

TMP=$(mktemp -d)
MOCK_PID=""
# shellcheck disable=SC2317  # invoked via the EXIT trap below
cleanup() {
	[ -n "$MOCK_PID" ] && kill "$MOCK_PID" 2>/dev/null
	rm -rf "$TMP"
}
trap cleanup EXIT

COOKIE="$TMP/cookie"
head -c 32 /dev/urandom >"$COOKIE"
SOCK="$TMP/control"

export TOR_CONTROL_SOCKET="$SOCK"
export TOR_CONTROL_COOKIE="$COOKIE"
export ANONSURF_STATE_DIR="$TMP/state"
export NEWNYM_STAMP="$TMP/state/newnym.stamp"

# Source the init script. The dispatcher at the bottom is guarded by
# BASH_SOURCE, so sourcing only defines the functions.
# shellcheck disable=SC1090
. "$INITD"

start_mock() { # mock args...
	rm -f "$SOCK"
	python3 "$MOCK" "$SOCK" "$@" >"$TMP/mock.out" 2>/dev/null &
	MOCK_PID=$!
	local _
	for _ in $(seq 1 50); do
		if grep -q ready "$TMP/mock.out" 2>/dev/null; then
			return 0
		fi
		sleep 0.1
	done
	return 1
}

stop_mock() {
	[ -n "$MOCK_PID" ] && kill "$MOCK_PID" 2>/dev/null
	[ -n "$MOCK_PID" ] && wait "$MOCK_PID" 2>/dev/null
	MOCK_PID=""
}

# ------------------------------------------------------------- success path
rm -f "$NEWNYM_STAMP"
if start_mock; then
	if tor_newnym >/dev/null 2>&1; then
		ok "success path: NEWNYM accepted (rc 0)"
	else
		no "success path: tor_newnym returned $?"
	fi
	if [ -f "$NEWNYM_STAMP" ]; then
		ok "success path: the rate-limit stamp was written"
	else
		no "success path: the rate-limit stamp was not written"
	fi
else
	no "success path: the mock did not start"
fi
stop_mock

# --------------------------------------------------- 10 second rate-limit guard
# The stamp from the success case above is fresh, so a second immediate call
# must be refused without even contacting Tor.
out=$(tor_newnym 2>&1)
rc=$?
if [ "$rc" -eq 3 ]; then
	ok "rate-limit guard: a second call within ${NEWNYM_MIN_INTERVAL}s is refused (rc 3)"
else
	no "rate-limit guard: expected rc 3, got $rc"
fi
if printf '%s' "$out" | grep -q "per ${NEWNYM_MIN_INTERVAL}s"; then
	ok "rate-limit guard: the message states the interval and that it was not sent"
else
	no "rate-limit guard: unexpected message: $out"
fi

# ------------------------------------------------------------- auth failure
rm -f "$NEWNYM_STAMP"
if start_mock --fail-auth; then
	out=$(tor_newnym 2>&1)
	rc=$?
	if [ "$rc" -ne 0 ]; then
		ok "auth-failure path: tor_newnym returns non-zero"
	else
		no "auth-failure path: tor_newnym returned 0"
	fi
	if printf '%s' "$out" | grep -qi "authentication"; then
		ok "auth-failure path: the 515 reply is reported, not success"
	else
		no "auth-failure path: unexpected message: $out"
	fi
	if [ ! -f "$NEWNYM_STAMP" ]; then
		ok "auth-failure path: no stamp written"
	else
		no "auth-failure path: a stamp was written despite failure"
	fi
else
	no "auth-failure path: the mock did not start"
fi
stop_mock

# --------------------------------------------------------- rejected signal (552)
rm -f "$NEWNYM_STAMP"
if start_mock --reject-signal; then
	out=$(tor_newnym 2>&1)
	rc=$?
	if [ "$rc" -ne 0 ]; then
		ok "rejected-signal path: tor_newnym returns non-zero"
	else
		no "rejected-signal path: tor_newnym returned 0"
	fi
	if printf '%s' "$out" | grep -qi "NEWNYM"; then
		ok "rejected-signal path: the 552 reply is reported"
	else
		no "rejected-signal path: unexpected message: $out"
	fi
	if [ ! -f "$NEWNYM_STAMP" ]; then
		ok "rejected-signal path: no stamp written"
	else
		no "rejected-signal path: a stamp was written despite rejection"
	fi
else
	no "rejected-signal path: the mock did not start"
fi
stop_mock

# ----------------------------------------------------------- socket missing
rm -f "$NEWNYM_STAMP" "$SOCK"
out=$(tor_newnym 2>&1)
rc=$?
if [ "$rc" -ne 0 ]; then
	ok "missing-socket path: tor_newnym returns non-zero"
else
	no "missing-socket path: tor_newnym returned 0"
fi
if printf '%s' "$out" | grep -qi "not found"; then
	ok "missing-socket path: the missing control socket is reported"
else
	no "missing-socket path: unexpected message: $out"
fi

# -------------------------------------------------------- connection refused
# A bound socket whose listener has exited gives ECONNREFUSED on connect.
rm -f "$NEWNYM_STAMP" "$SOCK"
python3 -I - "$SOCK" <<'PY'
import os, socket, sys
p = sys.argv[1]
if os.path.exists(p):
    os.unlink(p)
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(p)
s.listen(1)
# Process exits here; the socket file stays but nothing accepts.
PY
if [ -S "$SOCK" ]; then
	out=$(tor_newnym 2>&1)
	rc=$?
	if [ "$rc" -ne 0 ]; then
		ok "connection-refused path: tor_newnym returns non-zero"
	else
		no "connection-refused path: tor_newnym returned 0"
	fi
	if printf '%s' "$out" | grep -qiE "no reply|connection refused"; then
		ok "connection-refused path: the unreachable control port is reported"
	else
		no "connection-refused path: unexpected message: $out"
	fi
else
	echo "skip - connection-refused path: could not create a stale socket"
fi

# ------------------------------------------------- GETINFO (status uses this)
rm -f "$NEWNYM_STAMP"
if start_mock --getinfo status/circuit-established=1; then
	reply=$(tor_control_command "GETINFO status/circuit-established")
	rc=$?
	if [ "$rc" -eq 0 ] && printf '%s' "$reply" | grep -q "status/circuit-established=1"; then
		ok "GETINFO path: the control query used by 'status' returns the value"
	else
		no "GETINFO path: rc=$rc reply=$reply"
	fi
	val=$(tor_get_info status/circuit-established)
	if [ "$val" = "1" ]; then
		ok "tor_get_info extracts the value 'status' checks"
	else
		no "tor_get_info returned '$val'"
	fi
else
	no "GETINFO path: the mock did not start"
fi
stop_mock

echo
if [ "$failures" -eq 0 ]; then
	echo "all assertions passed"
	exit 0
fi
echo "$failures assertion(s) failed"
exit 1
