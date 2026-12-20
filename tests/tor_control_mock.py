#!/usr/bin/env python3
# Minimal mock of Tor's control port, for testing "anonsurf change" without a
# running Tor. Tor's control protocol is a line protocol over a socket, so the
# control-port code paths can be exercised against this stand-in.
#
# It listens on a UNIX socket and answers:
#   AUTHENTICATE "<cookie>"   -> "250 OK"      (or "515 Authentication failed"
#                                               with --fail-auth)
#   SIGNAL NEWNYM             -> "250 OK"      (or "552 ..." with --reject-signal)
#   GETINFO <key>             -> "250-<key>=<value>" then "250 OK"
#   QUIT                      -> "250 closing connection", then close
#
# Usage:
#   tor_control_mock.py <socket-path> [--fail-auth] [--reject-signal]
#                                     [--getinfo KEY=VALUE ...]
#
# No third-party dependencies. Serves a single connection and exits, which is
# all one "change" invocation needs.
import os
import socket
import sys


def main():
    args = sys.argv[1:]
    if not args:
        sys.stderr.write("usage: tor_control_mock.py <socket> [options]\n")
        return 2
    sock_path = args[0]
    fail_auth = "--fail-auth" in args
    reject_signal = "--reject-signal" in args
    getinfo = {}
    i = 1
    while i < len(args):
        if args[i] == "--getinfo" and i + 1 < len(args):
            key, _, value = args[i + 1].partition("=")
            getinfo[key] = value
            i += 2
        else:
            i += 1

    if os.path.exists(sock_path):
        os.unlink(sock_path)
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(sock_path)
    srv.listen(1)
    # Tell the launcher the socket is ready.
    sys.stdout.write("ready\n")
    sys.stdout.flush()
    # Serve connections one after another until killed, so a caller that opens
    # several control connections (as 'status' does) is handled. An idle
    # timeout keeps an orphaned mock from lingering.
    srv.settimeout(20)
    try:
        while True:
            try:
                conn, _ = srv.accept()
            except socket.timeout:
                return 0
            serve_connection(conn, fail_auth, reject_signal, getinfo)
    finally:
        try:
            os.unlink(sock_path)
        except OSError:
            pass
    return 0


def serve_connection(conn, fail_auth, reject_signal, getinfo):
    conn.settimeout(10)
    buf = b""
    try:
        while True:
            chunk = conn.recv(4096)
            if not chunk:
                break
            buf += chunk
            while b"\n" in buf:
                line, _, buf = buf.partition(b"\n")
                text = line.decode("latin-1").strip()
                reply = handle(text, fail_auth, reject_signal, getinfo)
                if reply is not None:
                    conn.sendall(reply)
                # Real Tor drops the connection after a failed AUTHENTICATE.
                if fail_auth and text.upper().startswith("AUTHENTICATE"):
                    return
                if text.upper().startswith("QUIT"):
                    return
    except OSError:
        pass
    finally:
        try:
            conn.close()
        except OSError:
            pass


def handle(line, fail_auth, reject_signal, getinfo):
    up = line.upper()
    if up.startswith("AUTHENTICATE"):
        if fail_auth:
            return b"515 Authentication failed: wrong cookie\r\n"
        return b"250 OK\r\n"
    if up.startswith("SIGNAL NEWNYM"):
        if reject_signal:
            return b"552 Unrecognized signal\r\n"
        return b"250 OK\r\n"
    if up.startswith("GETINFO"):
        key = line.split(None, 1)[1] if len(line.split(None, 1)) > 1 else ""
        value = getinfo.get(key, "")
        return ("250-%s=%s\r\n250 OK\r\n" % (key, value)).encode("latin-1")
    if up.startswith("QUIT"):
        return b"250 closing connection\r\n"
    return b"510 Unrecognized command\r\n"


if __name__ == "__main__":
    sys.exit(main())
