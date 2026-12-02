#!/usr/bin/env python3
"""Send real keysyms to Fcitx on the caller's session bus and assert its commit."""

import ctypes as C
import os
import sys
import time
from contextlib import contextmanager

LIB = C.CDLL("libsystemd.so.0")
PTR = C.c_void_p
STR = C.c_char_p
UINT = C.c_uint32


class BusError(C.Structure):
    _fields_ = [("name", STR), ("message", STR), ("_need_free", C.c_int)]


LIB.sd_bus_open_user.argtypes = [C.POINTER(PTR)]
LIB.sd_bus_close_unref.argtypes = [PTR]
LIB.sd_bus_close_unref.restype = PTR
LIB.sd_bus_set_method_call_timeout.argtypes = [PTR, C.c_uint64]
LIB.sd_bus_call_method.argtypes = [
    PTR, STR, STR, STR, STR, C.POINTER(BusError), C.POINTER(PTR), STR
]
LIB.sd_bus_error_free.argtypes = [C.POINTER(BusError)]
LIB.sd_bus_error_free.restype = None
LIB.sd_bus_message_unref.argtypes = [PTR]
LIB.sd_bus_message_unref.restype = PTR
LIB.sd_bus_message_read.argtypes = [PTR, STR]
LIB.sd_bus_message_enter_container.argtypes = [PTR, C.c_char, STR]
LIB.sd_bus_message_exit_container.argtypes = [PTR]
LIB.sd_bus_message_skip.argtypes = [PTR, STR]

FCITX = b"org.fcitx.Fcitx5"
IC_IFACE = b"org.fcitx.Fcitx.InputContext1"
IM_PATH = b"/org/freedesktop/portal/inputmethod"
IM_IFACE = b"org.fcitx.Fcitx.InputMethod1"
CTRL_PATH = b"/controller"
CTRL_IFACE = b"org.fcitx.Fcitx.Controller1"


def checked(result, label, *, allow_end=False):
    if result < 0:
        raise RuntimeError(f"{label}: {os.strerror(-result)}")
    if result == 0 and not allow_end:
        raise RuntimeError(f"{label}: unexpected end of D-Bus message")
    return result


@contextmanager
def call(session, path, interface, method, signature=b"", *arguments):
    reply = PTR()
    error = BusError()
    try:
        code = LIB.sd_bus_call_method(
            session, FCITX, path, interface, method, C.byref(error),
            C.byref(reply), signature, *arguments,
        )
        if code < 0 and error.message:
            raise RuntimeError(f"{method.decode()}: {error.message.decode(errors='replace')}")
        checked(code, method.decode(), allow_end=True)
        yield reply
    finally:
        LIB.sd_bus_error_free(C.byref(error))
        LIB.sd_bus_message_unref(reply)


def invoke(*args):
    with call(*args):
        pass


def read_string(reply, signature=b"s"):
    value = STR()
    checked(LIB.sd_bus_message_read(reply, signature, C.byref(value)), "read text")
    return value.value


def enter(reply, kind, content):
    return checked(
        LIB.sd_bus_message_enter_container(reply, kind, content),
        "enter container", allow_end=True,
    )


def leave(reply):
    checked(LIB.sd_bus_message_exit_container(reply), "leave container", allow_end=True)


def current_input_method(session):
    with call(session, CTRL_PATH, CTRL_IFACE, b"CurrentInputMethod") as reply:
        return read_string(reply)


def send_key(session, context, symbol, release):
    timestamp = int(time.monotonic() * 1000) & 0xFFFFFFFF
    with call(
        session, context, IC_IFACE, b"ProcessKeyEventBatch", b"uuubu",
        UINT(symbol), UINT(0), UINT(0), C.c_int(release), UINT(timestamp),
    ) as reply:
        if not enter(reply, b"a", b"(uv)"):
            raise RuntimeError("Fcitx returned no event array")
        while enter(reply, b"r", b"uv"):
            event = UINT()
            checked(LIB.sd_bus_message_read(reply, b"u", C.byref(event)), "event type")
            if event.value == 0:
                if not enter(reply, b"v", b"s"):
                    raise RuntimeError("Fcitx returned an empty commit")
                yield read_string(reply).decode("utf-8")
                leave(reply)
            else:
                checked(LIB.sd_bus_message_skip(reply, b"v"), "skip event")
            leave(reply)
        leave(reply)


def probe():
    session = PTR()
    checked(LIB.sd_bus_open_user(C.byref(session)), "connect to session bus", allow_end=True)
    try:
        checked(LIB.sd_bus_set_method_call_timeout(session, 3_000_000), "set bus timeout", allow_end=True)
        with call(
            session, IM_PATH, IM_IFACE, b"CreateInputContext", b"a(ss)",
            C.c_int(1), STR(b"program"), STR(b"mmga-pinyin-probe"),
        ) as reply:
            context = read_string(reply, b"o")
        try:
            invoke(session, context, IC_IFACE, b"FocusIn")
            original = current_input_method(session)
            activate = original.startswith(b"keyboard-")
            try:
                if activate:
                    invoke(session, CTRL_PATH, CTRL_IFACE, b"SetCurrentIM", b"s", STR(b"pinyin"))
                current = current_input_method(session)
                if current != b"pinyin":
                    raise RuntimeError(f"Expected the profile's default IM to be pinyin, got {current!r}")
                committed = []
                for char in "nihao ":
                    for release in (False, True):
                        committed.extend(send_key(session, context, ord(char), release))
            finally:
                if activate:
                    invoke(session, CTRL_PATH, CTRL_IFACE, b"Deactivate")
                invoke(session, context, IC_IFACE, b"FocusOut")
        finally:
            invoke(session, context, IC_IFACE, b"DestroyIC")
    finally:
        LIB.sd_bus_close_unref(session)

    if committed != ["你好"]:
        raise RuntimeError(f"Expected exactly one 你好 commit, got {committed!r}")
    print(f"PASS Fcitx Pinyin ProcessKeyEventBatch commit: {committed[0]}")


if __name__ == "__main__":
    try:
        probe()
    except RuntimeError as error:
        print(f"FAIL {error}", file=sys.stderr)
        sys.exit(1)
