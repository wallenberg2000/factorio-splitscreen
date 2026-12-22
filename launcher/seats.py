#!/usr/bin/env python3
"""Keeps two seats for the whole split-screen session (#25, #26).

Every game only ever sees one virtual controller, which never disappears; this program
passes the real controller on to it. So a controller can lose its connection, run out of
battery or be switched off for hours, and works again the moment it is back.

It also decides who is playing. A player is away after pressing Leave, or when their
controller has been gone for AWAY_AFTER seconds. Both games keep running: layout.sh hides
the one that is away and gives the other the whole screen. The player is back when their
controller comes back, or (after Leave) when they press A or Start.

Usage: seats.py <couch home> <event node of seat 1> <event node of seat 2>
Files in state/: virtual-pads ("event24 event25", written when ready), seats-active,
seats-manual (the join screen is shown: let the players press buttons on it).
"""
import array
import fcntl
import glob
import os
import select
import signal
import socket
import struct
import subprocess
import sys
import time

AWAY_AFTER = float(os.environ.get("COUCH_AWAY_AFTER", "10"))
UDP_PORT = int(os.environ.get("COUCH_UDP_PORT", "34300"))
HERE = os.path.dirname(os.path.abspath(__file__))
SEATS = (1, 2)

EV_SYN, EV_KEY, EV_ABS = 0, 1, 3
BTN_SOUTH, BTN_START, BTN_MODE = 0x130, 0x13B, 0x13C
EVENT = struct.Struct("llHHi")

# <linux/input.h> and <linux/uinput.h>
EVIOCGID, EVIOCGRAB = 0x80084502, 0x40044590
UI_SET_EVBIT, UI_SET_KEYBIT, UI_SET_ABSBIT = 0x40045564, 0x40045565, 0x40045567
UI_DEV_SETUP, UI_ABS_SETUP, UI_DEV_CREATE = 0x405C5503, 0x401C5504, 0x5501


def log(text):
    print("[seats %s] %s" % (time.strftime("%T"), text), flush=True)


def _ior(kind, number, length):
    return 0x80000000 | (length << 16) | (ord(kind) << 8) | number


def _read(fd, request, length):
    buf = array.array("B", bytes(length))
    fcntl.ioctl(fd, request, buf)
    return buf.tobytes()


def _bits(fd, ev, length=96):
    raw = _read(fd, _ior("E", 0x20 + ev, length), length)
    return [i for i in range(length * 8) if raw[i // 8] >> (i % 8) & 1]


def sys_text(node, name):
    try:
        with open("/sys/class/input/%s/device/%s" % (node, name)) as f:
            return f.read().strip()
    except OSError:
        return ""


def list_pads():
    """Real controllers now plugged in, from common.sh: [(node, brand)]."""
    out = subprocess.run(["bash", "-c", 'source "$1/common.sh" && list_pads', "-", HERE],
                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True).stdout
    return [tuple(line.split(" ")[:2]) for line in out.splitlines() if line]


class Seat:
    def __init__(self, number, node, brand):
        self.number, self.brand = number, brand
        self.uniq = sys_text(node, "uniq")
        self.real = None
        self.node = node
        self.gone_since = None
        self.left = False
        self.left_at = 0.0
        self.pressed = set()
        self.open_real(node)
        self.create_virtual()

    # --- the real controller
    def open_real(self, node):
        self.real = os.open("/dev/input/" + node, os.O_RDWR | os.O_NONBLOCK)
        self.node, self.gone_since = node, None

    def close_real(self):
        if self.real is not None:
            try:
                os.close(self.real)
            except OSError:
                pass
            self.real = None
            self.gone_since = time.monotonic()

    def grab(self, on):
        if self.real is not None:
            try:
                fcntl.ioctl(self.real, EVIOCGRAB, 1 if on else 0)
            except OSError:
                pass

    # --- the virtual one: the same model, so the game shows the right button pictures
    def create_virtual(self):
        fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
        self.keys, self.axes = _bits(self.real, EV_KEY), {}
        for ev in (EV_KEY, EV_ABS):
            fcntl.ioctl(fd, UI_SET_EVBIT, ev)
        for key in self.keys:
            fcntl.ioctl(fd, UI_SET_KEYBIT, key)
        ids = _read(self.real, EVIOCGID, 8)
        name = (sys_text(self.node, "name") or "Controller").encode()[:79]
        fcntl.ioctl(fd, UI_DEV_SETUP, struct.pack("8s80sI", ids, name, 0))
        for axis in _bits(self.real, EV_ABS, 8):
            info = _read(self.real, _ior("E", 0x40 + axis, 24), 24)
            self.axes[axis] = struct.unpack("6i", info)
            fcntl.ioctl(fd, UI_SET_ABSBIT, axis)
            fcntl.ioctl(fd, UI_ABS_SETUP, struct.pack("HH24s", axis, 0, info))
        fcntl.ioctl(fd, UI_DEV_CREATE)
        self.virtual = fd
        sysname = _read(fd, _ior("U", 44, 64), 64).split(b"\0")[0].decode()
        for _ in range(50):
            found = glob.glob("/sys/devices/virtual/input/%s/event*" % sysname)
            if found and os.access("/dev/input/" + os.path.basename(found[0]), os.R_OK | os.W_OK):
                self.virtual_node = os.path.basename(found[0])
                return
            time.sleep(0.1)
        raise RuntimeError("virtual controller did not appear")

    def send(self, kind, code, value):
        try:
            os.write(self.virtual, EVENT.pack(0, 0, kind, code, value))
        except OSError:
            pass  # queue full for a moment

    def let_go(self):
        """Release every button and centre the sticks, so nobody keeps walking."""
        for key in self.pressed:
            self.send(EV_KEY, key, 0)
        self.pressed.clear()
        for axis, (_, low, high, _, _, _) in self.axes.items():
            self.send(EV_ABS, axis, 0 if low == 0 and axis in (2, 5) else (low + high + 1) // 2)
        self.send(EV_SYN, 0, 0)

    def read(self, forward):
        """Pass waiting input on. Returns the buttons that were pressed."""
        pressed = set()
        try:
            data = os.read(self.real, EVENT.size * 64)
        except BlockingIOError:
            return pressed
        except OSError:
            data = b""
        if not data:
            self.close_real()
            self.let_go()
            return pressed
        for _, _, kind, code, value in EVENT.iter_unpack(data):
            if kind == EV_KEY and value == 1:
                pressed.add(code)
            if not forward or kind not in (EV_KEY, EV_ABS, EV_SYN) or code == BTN_MODE and kind == EV_KEY:
                continue
            if kind == EV_KEY:
                (self.pressed.add if value else self.pressed.discard)(code)
            self.send(kind, code, value)
        return pressed

    @property
    def away(self):
        return self.left or (self.gone_since is not None
                             and time.monotonic() - self.gone_since >= AWAY_AFTER)


class Session:
    def __init__(self, home, pads):
        self.home, self.state = home, os.path.join(home, "state")
        known = dict(list_pads())
        self.seats = [Seat(n, node, known.get(node, "other")) for n, node in zip(SEATS, pads)]
        self.udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.shown = (1, 2)        # seats on screen
        self.layout = None         # layout.sh while it runs
        self.applied = (1, 2)
        self.told = None
        self.told_at = 0.0
        self.started = False
        for seat in self.seats:
            seat.grab(True)        # PartyDeck must only see the virtual controllers
        self.write("virtual-pads", " ".join(s.virtual_node for s in self.seats))
        self.write("seats-active", str(os.getpid()))
        log("Seats: " + ", ".join("%d = %s (%s -> %s)" % (s.number, s.brand, s.node, s.virtual_node)
                                  for s in self.seats))

    def path(self, name):
        return os.path.join(self.state, name)

    def write(self, name, text):
        with open(self.path(name) + ".tmp", "w") as f:
            f.write(text + "\n")
        os.replace(self.path(name) + ".tmp", self.path(name))

    def host(self):
        try:
            with open(self.path("host-player")) as f:
                return int(f.read())
        except (OSError, ValueError):
            return None

    def tell_mod(self, text):
        host = self.host()
        if host:
            self.udp.sendto(text.encode(), ("127.0.0.1", UDP_PORT + host))

    def look_for_pads(self):
        """A controller that came back takes its old seat: the same one first, then the same
        brand, then whichever seat is free."""
        missing = [s for s in self.seats if s.real is None]
        if not missing:
            return
        used = {s.node for s in self.seats if s.real is not None}
        free = [(node, brand, sys_text(node, "uniq")) for node, brand in list_pads() if node not in used]
        for match in (lambda s, p: s.uniq and s.uniq == p[2], lambda s, p: s.brand == p[1],
                      lambda s, p: True):
            for seat in [s for s in missing if s.real is None]:
                pad = next((p for p in free if match(seat, p)), None)
                if not pad:
                    continue
                try:
                    seat.open_real(pad[0])
                except OSError:
                    continue
                free.remove(pad)
                seat.left = False
                log("Seat %d: controller is back (%s %s)." % (seat.number, pad[1], pad[0]))

    def check_leave(self):
        for n in SEATS:
            path = os.path.join(self.home, "players", "p%d" % n, "data", "script-output",
                                "couch-handover-ready.txt")
            try:
                with open(path) as f:
                    fields = dict(l.strip().split("=", 1) for l in f if "=" in l)
                os.remove(path)
                seat = self.seats[int(fields["player_index"]) - 1]
            except (OSError, ValueError, KeyError, IndexError):
                continue
            if seat.left:
                continue           # both games write the file
            if all(s.away for s in self.seats if s is not seat):
                log("Seat %d leaves and nobody else is playing: save and quit." % seat.number)
                self.tell_mod("couch-quit")
                continue
            log("Seat %d leaves." % seat.number)
            seat.left, seat.left_at = True, time.monotonic()
            seat.let_go()

    def update(self):
        if not self.started:
            self.started = os.path.exists(self.path("games-started"))
            if not self.started:
                return
            for seat in self.seats:
                seat.grab(False)   # so Steam's own button keeps working
        self.look_for_pads()
        self.check_leave()
        playing = tuple(s.number for s in self.seats if not s.away)
        if playing and playing != self.shown:
            log("On screen: " + (" and ".join("seat %d" % n for n in playing)))
            self.shown = playing
        if self.layout is not None and self.layout.poll() is not None:
            self.layout = None
        if self.layout is None and self.applied != self.shown:
            self.applied = self.shown
            self.layout = subprocess.Popen(
                ["bash", os.path.join(HERE, "layout.sh"), self.home,
                 "both" if len(self.shown) == 2 else str(self.shown[0])], stdin=subprocess.DEVNULL)
        # The mod needs to know as well (minimap, keeping the character safe). Repeated,
        # because nobody listens while a world is loading.
        away = "couch-away %d" % sum(s.number for s in self.seats if s.number not in self.shown)
        if away != self.told or time.monotonic() - self.told_at > 3:
            self.told, self.told_at = away, time.monotonic()
            self.tell_mod(away)

    def run(self):
        next_update = 0.0
        while True:
            fds = {s.real: s for s in self.seats if s.real is not None}
            ready = select.select(list(fds), [], [], max(0.0, next_update - time.monotonic()))[0]
            for fd in ready:
                seat = fds[fd]
                forward = not seat.left and (self.started or os.path.exists(self.path("seats-manual")))
                pressed = seat.read(forward)
                if seat.left and pressed & {BTN_SOUTH, BTN_START} and time.monotonic() - seat.left_at > 1:
                    log("Seat %d is back." % seat.number)
                    seat.left = False
                    next_update = 0.0
            if time.monotonic() >= next_update:
                next_update = time.monotonic() + 0.5
                try:
                    self.update()
                except (OSError, subprocess.SubprocessError) as error:
                    log("Problem: %s" % error)

    def close(self):
        for name in ("seats-active", "virtual-pads", "seats-manual"):
            try:
                os.remove(self.path(name))
            except OSError:
                pass


def main():
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    session = Session(sys.argv[1], sys.argv[2:4])
    try:
        session.run()
    finally:
        session.close()


if __name__ == "__main__":
    main()
