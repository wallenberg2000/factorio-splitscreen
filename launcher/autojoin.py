#!/usr/bin/env python3
"""Press the buttons on PartyDeck's join screen for the players (#24).

The join screen reads the controllers' event nodes directly: A adds that controller as the
next player, Start launches. Linux hands an event written to such a node to everyone reading
it, so we "press" A on each controller in seat order and then Start.

Usage: autojoin.py <event node of seat 1> <event node of seat 2>   (e.g. event7 event15)
"""
import struct
import sys
import time

EV_SYN, EV_KEY = 0, 1
BTN_SOUTH, BTN_START = 0x130, 0x13B


def press(node, button):
    with open("/dev/input/" + node, "wb", buffering=0) as dev:
        for value in (1, 0):
            dev.write(struct.pack("llHHi", 0, 0, EV_KEY, button, value))
            dev.write(struct.pack("llHHi", 0, 0, EV_SYN, 0, 0))
            time.sleep(0.12)


def main():
    seats = sys.argv[1:3]
    for node in seats:
        press(node, BTN_SOUTH)
        time.sleep(0.4)
    press(seats[0], BTN_START)


if __name__ == "__main__":
    main()
