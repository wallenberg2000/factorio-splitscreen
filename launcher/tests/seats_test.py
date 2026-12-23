#!/usr/bin/env python3
"""Tests seats.py with made-up controllers: needs Linux and access to /dev/uinput.

A made-up controller plays the real one, so switching it off is destroying it. Checks what
the game would see, what goes on screen (layout.sh is replaced) and what the mod is told.
"""
import fcntl
import glob
import os
import select
import socket
import struct
import sys
import tempfile
import threading
import time

if not os.access("/dev/uinput", os.W_OK):
    print("SKIP: no access to /dev/uinput")
    sys.exit(0)
os.environ.update(COUCH_AWAY_AFTER="1", COUCH_UDP_PORT="34410")
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import seats  # noqa: E402

failed = False


def check(name, good):
    global failed
    print("  [%s] %s" % ("OK" if good else "FAIL", name), flush=True)
    failed = failed or not good


def wait(what, seconds=4):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if what():
            return True
        time.sleep(0.05)
    return False


class FakePad:
    def __init__(self, name):
        self.name = name
        self.on()

    def on(self):
        self.fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
        fcntl.ioctl(self.fd, seats.UI_SET_EVBIT, seats.EV_KEY)
        fcntl.ioctl(self.fd, seats.UI_SET_EVBIT, seats.EV_ABS)
        for key in (seats.BTN_SOUTH, seats.BTN_START, seats.BTN_MODE):
            fcntl.ioctl(self.fd, seats.UI_SET_KEYBIT, key)
        fcntl.ioctl(self.fd, seats.UI_SET_ABSBIT, 0)
        fcntl.ioctl(self.fd, seats.UI_DEV_SETUP, struct.pack("4H80sI", 3, 0x1209, 1, 1, self.name.encode(), 0))
        fcntl.ioctl(self.fd, seats.UI_ABS_SETUP, struct.pack("HH6i", 0, 0, 128, 0, 255, 0, 0, 0))
        fcntl.ioctl(self.fd, seats.UI_DEV_CREATE)
        name = seats._read(self.fd, seats._ior("U", 44, 64), 64).split(b"\0")[0].decode()
        assert wait(lambda: glob.glob("/sys/devices/virtual/input/%s/event*" % name))
        self.node = os.path.basename(glob.glob("/sys/devices/virtual/input/%s/event*" % name)[0])
        assert wait(lambda: os.access("/dev/input/" + self.node, os.R_OK | os.W_OK))

    def off(self):
        os.close(self.fd)
        self.fd = None

    def event(self, kind, code, value):
        os.write(self.fd, seats.EVENT.pack(0, 0, kind, code, value) + seats.EVENT.pack(0, 0, 0, 0, 0))

    def press(self, key):
        self.event(seats.EV_KEY, key, 1)
        self.event(seats.EV_KEY, key, 0)


left, right = FakePad("Fake left"), FakePad("Fake right")
seats.list_pads = lambda: [(p.node, b) for p, b in ((left, "playstation"), (right, "8bitdo")) if p.fd is not None]

home = tempfile.mkdtemp()
state = os.path.join(home, "state")
for n in (1, 2):
    os.makedirs("%s/players/p%d/data/script-output" % (home, n))
os.makedirs(state)
seats.HERE = home
shown = os.path.join(home, "shown")
with open(os.path.join(home, "layout.sh"), "w") as f:
    f.write('echo "$2" >> "%s"\n' % shown)
udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
udp.bind(("127.0.0.1", 34411))
udp.settimeout(0.1)
told = []


def listen():
    while True:
        try:
            told.append(udp.recv(100).decode())
        except socket.timeout:
            pass


threading.Thread(target=listen, daemon=True).start()
session = seats.Session(home, [left.node, right.node])
threading.Thread(target=session.run, daemon=True).start()
virtual = [open("/dev/input/" + s.virtual_node, "rb", buffering=0) for s in session.seats]


def seen(seat):
    """Everything the game of this seat has received."""
    events = []
    while select.select([virtual[seat - 1]], [], [], 0.3)[0]:
        events.append(seats.EVENT.unpack(virtual[seat - 1].read(seats.EVENT.size))[2:])
    return [e for e in events if e[0] != seats.EV_SYN]


def screen():
    try:
        return open(shown).read().split()
    except OSError:
        return []


def leave(seat):
    for n in (1, 2):   # both games write the file
        with open("%s/players/p%d/data/script-output/couch-handover-ready.txt" % (home, n), "w") as f:
            f.write("save=x.zip\ntick=1\nplayer_index=%d\n" % seat)


A = (seats.EV_KEY, seats.BTN_SOUTH, 1)
print("== before the games are there")
right.press(seats.BTN_SOUTH)
check("buttons are kept from PartyDeck's join screen", seen(2) == [])
open(os.path.join(state, "games-started"), "w").close()
open(os.path.join(state, "host-player"), "w").write("1\n")
time.sleep(0.8)
right.press(seats.BTN_SOUTH)
right.press(seats.BTN_MODE)
check("buttons reach only their own game, without the Steam button", A in seen(2) and seen(1) == [])

print("== controller switched off while walking")
right.event(seats.EV_ABS, 0, 255)
check("stick arrives", (seats.EV_ABS, 0, 255) in seen(2))
right.off()
check("the character stops", (seats.EV_ABS, 0, 128) in seen(2))
check("still split at first", screen() == [])
check("the left player gets the whole screen", wait(lambda: screen() == ["1"]))
check("the mod knows", wait(lambda: told and told[-1] == "couch-away 2"))
right.on()
check("controller on: split screen again", wait(lambda: screen() == ["1", "both"]))
check("the mod knows", wait(lambda: told[-1] == "couch-away 0"))
right.press(seats.BTN_SOUTH)
check("the same game hears it again", A in seen(2))

print("== short dropout")
left.off(); time.sleep(0.4); left.on(); time.sleep(1.5)
left.press(seats.BTN_SOUTH)
check("nothing changes on screen and it works again", screen() == ["1", "both"] and A in seen(1))

print("== Leave button")
leave(1)
check("the right player gets the whole screen", wait(lambda: screen()[-1] == "2"))
time.sleep(1.1)
left.event(seats.EV_ABS, 0, 0)
seen(1)
check("moving a stick does not bring them back", screen()[-1] == "2")
left.press(seats.BTN_SOUTH)
check("A does", wait(lambda: screen()[-1] == "both"))
check("that A does not reach the game", A not in seen(1))

print("== both gone")
leave(1); wait(lambda: screen()[-1] == "2")
count = len(screen())
leave(2)
check("the last one leaving saves and quits", wait(lambda: "couch-quit" in told))
right.off(); time.sleep(2)
check("the picture stays when nobody is left", len(screen()) == count)
left.press(seats.BTN_SOUTH)
check("whoever comes back gets the screen", wait(lambda: screen()[-1] == "1"))

print("FAILED" if failed else "PASSED")
os._exit(1 if failed else 0)
