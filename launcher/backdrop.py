#!/usr/bin/env python3
"""A plain dark window behind the game, open for the whole split-screen session.

Each player's gamescope hides its half of the screen when the last window in it closes. A
game that is restarted (picking a world, joining, taking over) then waits forever for a
screen that never comes back, and PartyDeck's own menu shows through. With this window
always there, that half stays put and is simply dark while the game restarts.

Uses libX11 through ctypes, so nothing has to be installed. Usage: backdrop.py [width height]
"""
import ctypes
import sys

BACKGROUND = 0x141414  # the dark grey of Factorio's own loading screen


def main():
    x = ctypes.CDLL("libX11.so.6")
    ptr, ulong, uint, cint = ctypes.c_void_p, ctypes.c_ulong, ctypes.c_uint, ctypes.c_int
    x.XOpenDisplay.restype = ptr
    x.XOpenDisplay.argtypes = [ctypes.c_char_p]
    x.XDefaultRootWindow.restype = ulong
    x.XDefaultRootWindow.argtypes = [ptr]
    x.XCreateSimpleWindow.restype = ulong
    x.XCreateSimpleWindow.argtypes = [ptr, ulong, cint, cint, uint, uint, uint, ulong, ulong]
    x.XStoreName.argtypes = [ptr, ulong, ctypes.c_char_p]
    x.XMapWindow.argtypes = [ptr, ulong]
    x.XNextEvent.argtypes = [ptr, ptr]

    width, height = (int(v) for v in sys.argv[1:3]) if len(sys.argv) > 2 else (1920, 1080)
    display = x.XOpenDisplay(None)
    if not display:
        sys.exit("backdrop: no display")
    window = x.XCreateSimpleWindow(display, x.XDefaultRootWindow(display),
                                   0, 0, width, height, 0, BACKGROUND, BACKGROUND)
    x.XStoreName(display, window, b"Factorio is loading")
    x.XMapWindow(display, window)
    event = ctypes.create_string_buffer(256)  # larger than any XEvent
    while True:  # ends when the display closes or we are stopped
        x.XNextEvent(display, event)


if __name__ == "__main__":
    main()
