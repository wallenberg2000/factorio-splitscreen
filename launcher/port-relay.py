#!/usr/bin/env python3
"""Fixed local port in front of the game host.

Factorio picks a random port with --host, and --mp-connect needs the port when the game
starts. So the joining game connects to a fixed port here, and packets are passed to the
real port once the host has written it down. That way both games can load side by side.

Usage: port-relay.py <listen port> <file with the host's port>
"""
import select
import socket
import sys


def main():
    listen_port, port_file = int(sys.argv[1]), sys.argv[2]
    front = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    front.bind(("127.0.0.1", listen_port))
    if front.getsockname()[1] != listen_port:
        return 1
    back = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    back.bind(("127.0.0.1", 0))
    for s in (front, back):
        for opt in (socket.SO_RCVBUF, socket.SO_SNDBUF):
            s.setsockopt(socket.SOL_SOCKET, opt, 4 * 1024 * 1024)
    client = None
    host = None
    while True:
        for s in select.select([front, back], [], [])[0]:
            try:
                data, addr = s.recvfrom(65535)
                if s is front:
                    client = addr
                    if host is None:
                        try:
                            with open(port_file) as f:
                                host = ("127.0.0.1", int(f.read()))
                        except (OSError, ValueError):
                            continue  # not hosting yet; the game asks again
                    back.sendto(data, host)
                elif client:
                    front.sendto(data, client)
            except OSError:
                pass  # e.g. "connection refused" while a game closes


if __name__ == "__main__":
    sys.exit(main())
