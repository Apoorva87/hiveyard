"""Run as the guest desktop user. Write a single JPEG of its Xfce display."""
import ctypes as c
import os
from pathlib import Path
import re
import stat
import sys


def bind(library, name, result, *arguments):
    function = getattr(library, name)
    function.restype = result
    function.argtypes = arguments
    return function


def capture():
    sockets = []
    for path in Path("/tmp/.X11-unix").glob("X*"):
        info = path.lstat()
        if (re.fullmatch(r"X[0-9]+", path.name) and stat.S_ISSOCK(info.st_mode)
                and info.st_uid == os.geteuid()):
            sockets.append(path)
    if not sockets:
        return 3  # The managed desktop starts on demand.
    if len(sockets) != 1:
        return 1
    os.environ.update(DISPLAY=":" + sockets[0].name[1:], GDK_BACKEND="x11")
    # These GTK 3 libraries ship with the Xfce desktop layer. This short-lived
    # process owns its GDK connection, pixel buffer and encoder allocation.
    gdk = c.CDLL("libgdk-3.so.0")
    pixbuf = c.CDLL("libgdk_pixbuf-2.0.so.0")
    pointer = c.c_void_p
    if not bind(gdk, "gdk_init_check", c.c_int, pointer, pointer)(None, None):
        return 1
    root = bind(gdk, "gdk_get_default_root_window", pointer)()
    if not root:
        return 1
    w = bind(gdk, "gdk_window_get_width", c.c_int, pointer)(root)
    h = bind(gdk, "gdk_window_get_height", c.c_int, pointer)(root)
    if min(w, h) < 1 or w*h > 32_000_000:
        return 1
    grab = bind(gdk, "gdk_pixbuf_get_from_window", pointer, pointer, *([c.c_int] * 4))
    frame = grab(root, 0, 0, w, h)
    if not frame:
        return 1
    encode = bind(pixbuf, "gdk_pixbuf_save_to_bufferv", c.c_int, pointer, c.POINTER(pointer),
                  c.POINTER(c.c_size_t), c.c_char_p, pointer, pointer, pointer)
    buffer, length = pointer(), c.c_size_t()
    if not encode(frame, c.byref(buffer), c.byref(length), b"jpeg", None, None, None):
        return 1
    sys.stdout.buffer.write(c.string_at(buffer, length.value))
    return 0


if __name__ == "__main__":
    sys.exit(capture())
