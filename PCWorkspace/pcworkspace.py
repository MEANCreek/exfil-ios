"""PC Workspace: lets Claude see and control one display of a Windows PC over MCP.

Modelled on how Yosei for Mac exposes its workspace display: the same tool names
(take_control, see, elements, click, act, type, key, scroll, drag, move, open,
clipboard_get/set, canvas, status, release_control), the same PAUSED / LOCKED / WAIT
answers, an approval prompt with "Always allow", and a banner with Pause / Stop.

Run it on the PC:   python pcworkspace.py
List displays:      python pcworkspace.py --list-monitors
"""

from __future__ import annotations

import argparse
import asyncio
import ctypes
import hmac
import inspect
import io
import json
import math
import os
import queue
import secrets
import shutil
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from typing import Literal, Optional

if sys.platform != "win32":
    sys.exit("PC Workspace runs on Windows. Copy this folder to the PC and run it there.")

import ctypes.wintypes as wt  # noqa: E402
import winreg  # noqa: E402

# Physical pixels everywhere: screenshots, cursor and window positions all agree.
try:
    ctypes.windll.user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))  # per-monitor v2
except Exception:
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(2)
    except Exception:
        pass

import mss  # noqa: E402
import psutil  # noqa: E402
import pyperclip  # noqa: E402
import uiautomation as auto  # noqa: E402
import uvicorn  # noqa: E402
from PIL import Image  # noqa: E402
from pydantic import BaseModel  # noqa: E402
from mcp.server.fastmcp import FastMCP  # noqa: E402
from mcp.server.fastmcp import Image as MCPImage  # noqa: E402

# --------------------------------------------------------------------------- config

APP_DIR = os.path.join(os.environ.get("APPDATA", os.path.expanduser("~")), "PCWorkspace")
CONFIG_PATH = os.path.join(APP_DIR, "config.json")
LOG_PATH = os.path.join(APP_DIR, "pcworkspace.log")

DEFAULTS = {
    "host": "tailscale",   # "tailscale" = this PC's Tailscale IP; or "127.0.0.1", "0.0.0.0", an IP
    "port": 7703,
    "monitor": "auto",     # "auto" (a virtual display if there is one, else primary), "primary", or 1, 2, ...
    "always_allow": False,
    "ocr_lang": "en",
    "token": "",
}

MAX_EDGE = 1568           # screenshot long edge, sized for Claude's vision
MAX_PIXELS = 1_150_000


def load_config() -> dict:
    os.makedirs(APP_DIR, exist_ok=True)
    cfg = dict(DEFAULTS)
    if os.path.exists(CONFIG_PATH):
        with open(CONFIG_PATH, encoding="utf-8") as f:
            cfg.update(json.load(f))
    if not cfg["token"]:
        cfg["token"] = secrets.token_urlsafe(32)
        save_config(cfg)
    return cfg


def save_config(cfg: dict) -> None:
    os.makedirs(APP_DIR, exist_ok=True)
    tmp = CONFIG_PATH + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2)
    os.replace(tmp, CONFIG_PATH)


CONFIG: dict = {}


def log(msg: str) -> None:
    line = time.strftime("%H:%M:%S ") + msg
    print(line, flush=True)
    try:
        with open(LOG_PATH, "a", encoding="utf-8") as f:
            f.write(time.strftime("%Y-%m-%d ") + line + "\n")
    except OSError:
        pass


# --------------------------------------------------------------------------- Win32

user32 = ctypes.WinDLL("user32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
shell32 = ctypes.WinDLL("shell32", use_last_error=True)
dwmapi = ctypes.WinDLL("dwmapi")

ULONG_PTR = ctypes.c_size_t
LONG_PTR = ctypes.c_ssize_t


def _fn(dll, name, restype, *argtypes):
    f = getattr(dll, name)
    f.restype = restype
    f.argtypes = argtypes
    return f


class MOUSEINPUT(ctypes.Structure):
    _fields_ = [("dx", wt.LONG), ("dy", wt.LONG), ("mouseData", wt.DWORD),
                ("dwFlags", wt.DWORD), ("time", wt.DWORD), ("dwExtraInfo", ULONG_PTR)]


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [("wVk", wt.WORD), ("wScan", wt.WORD), ("dwFlags", wt.DWORD),
                ("time", wt.DWORD), ("dwExtraInfo", ULONG_PTR)]


class HARDWAREINPUT(ctypes.Structure):
    _fields_ = [("uMsg", wt.DWORD), ("wParamL", wt.WORD), ("wParamH", wt.WORD)]


class _INPUTUNION(ctypes.Union):
    _fields_ = [("mi", MOUSEINPUT), ("ki", KEYBDINPUT), ("hi", HARDWAREINPUT)]


class INPUT(ctypes.Structure):
    _fields_ = [("type", wt.DWORD), ("u", _INPUTUNION)]


class LASTINPUTINFO(ctypes.Structure):
    _fields_ = [("cbSize", wt.UINT), ("dwTime", wt.DWORD)]


class MONITORINFOEXW(ctypes.Structure):
    _fields_ = [("cbSize", wt.DWORD), ("rcMonitor", wt.RECT), ("rcWork", wt.RECT),
                ("dwFlags", wt.DWORD), ("szDevice", wt.WCHAR * 32)]


class DISPLAY_DEVICEW(ctypes.Structure):
    _fields_ = [("cb", wt.DWORD), ("DeviceName", wt.WCHAR * 32), ("DeviceString", wt.WCHAR * 128),
                ("StateFlags", wt.DWORD), ("DeviceID", wt.WCHAR * 128), ("DeviceKey", wt.WCHAR * 128)]


MONITORENUMPROC = ctypes.WINFUNCTYPE(wt.BOOL, wt.HMONITOR, wt.HDC, ctypes.POINTER(wt.RECT), wt.LPARAM)
WNDENUMPROC = ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)

SendInput = _fn(user32, "SendInput", wt.UINT, wt.UINT, ctypes.POINTER(INPUT), ctypes.c_int)
SetCursorPos = _fn(user32, "SetCursorPos", wt.BOOL, ctypes.c_int, ctypes.c_int)
GetCursorPos = _fn(user32, "GetCursorPos", wt.BOOL, ctypes.POINTER(wt.POINT))
GetLastInputInfo = _fn(user32, "GetLastInputInfo", wt.BOOL, ctypes.POINTER(LASTINPUTINFO))
GetTickCount = _fn(kernel32, "GetTickCount", wt.DWORD)
VkKeyScanW = _fn(user32, "VkKeyScanW", ctypes.c_short, wt.WCHAR)
OpenInputDesktop = _fn(user32, "OpenInputDesktop", wt.HANDLE, wt.DWORD, wt.BOOL, wt.DWORD)
CloseDesktop = _fn(user32, "CloseDesktop", wt.BOOL, wt.HANDLE)
GetUserObjectInformationW = _fn(user32, "GetUserObjectInformationW", wt.BOOL,
                                wt.HANDLE, ctypes.c_int, ctypes.c_void_p, wt.DWORD, ctypes.POINTER(wt.DWORD))
EnumDisplayMonitors = _fn(user32, "EnumDisplayMonitors", wt.BOOL, wt.HDC, ctypes.c_void_p, MONITORENUMPROC, wt.LPARAM)
GetMonitorInfoW = _fn(user32, "GetMonitorInfoW", wt.BOOL, wt.HMONITOR, ctypes.POINTER(MONITORINFOEXW))
EnumDisplayDevicesW = _fn(user32, "EnumDisplayDevicesW", wt.BOOL, wt.LPCWSTR, wt.DWORD, ctypes.POINTER(DISPLAY_DEVICEW), wt.DWORD)
EnumWindows = _fn(user32, "EnumWindows", wt.BOOL, WNDENUMPROC, wt.LPARAM)
IsWindowVisible = _fn(user32, "IsWindowVisible", wt.BOOL, wt.HWND)
IsIconic = _fn(user32, "IsIconic", wt.BOOL, wt.HWND)
GetWindowTextLengthW = _fn(user32, "GetWindowTextLengthW", ctypes.c_int, wt.HWND)
GetWindowTextW = _fn(user32, "GetWindowTextW", ctypes.c_int, wt.HWND, wt.LPWSTR, ctypes.c_int)
GetWindowRect = _fn(user32, "GetWindowRect", wt.BOOL, wt.HWND, ctypes.POINTER(wt.RECT))
GetWindowThreadProcessId = _fn(user32, "GetWindowThreadProcessId", wt.DWORD, wt.HWND, ctypes.POINTER(wt.DWORD))
GetForegroundWindow = _fn(user32, "GetForegroundWindow", wt.HWND)
SetForegroundWindow = _fn(user32, "SetForegroundWindow", wt.BOOL, wt.HWND)
ShowWindow = _fn(user32, "ShowWindow", wt.BOOL, wt.HWND, ctypes.c_int)
SetWindowPos = _fn(user32, "SetWindowPos", wt.BOOL, wt.HWND, wt.HWND, ctypes.c_int, ctypes.c_int,
                   ctypes.c_int, ctypes.c_int, wt.UINT)
GetParent = _fn(user32, "GetParent", wt.HWND, wt.HWND)
GetWindowLongPtrW = _fn(user32, "GetWindowLongPtrW", LONG_PTR, wt.HWND, ctypes.c_int)
SetWindowLongPtrW = _fn(user32, "SetWindowLongPtrW", LONG_PTR, wt.HWND, ctypes.c_int, LONG_PTR)
RegisterHotKey = _fn(user32, "RegisterHotKey", wt.BOOL, wt.HWND, ctypes.c_int, wt.UINT, wt.UINT)
GetMessageW = _fn(user32, "GetMessageW", wt.BOOL, ctypes.POINTER(wt.MSG), wt.HWND, wt.UINT, wt.UINT)
ShellExecuteW = _fn(shell32, "ShellExecuteW", ctypes.c_void_p, wt.HWND, wt.LPCWSTR, wt.LPCWSTR,
                    wt.LPCWSTR, wt.LPCWSTR, ctypes.c_int)
DwmGetWindowAttribute = _fn(dwmapi, "DwmGetWindowAttribute", ctypes.c_long, wt.HWND, wt.DWORD,
                            ctypes.c_void_p, wt.DWORD)

INPUT_MOUSE, INPUT_KEYBOARD = 0, 1
MOUSEEVENTF = {"left": (0x0002, 0x0004), "right": (0x0008, 0x0010)}
MOUSEEVENTF_WHEEL, MOUSEEVENTF_HWHEEL = 0x0800, 0x1000
KEYEVENTF_EXTENDEDKEY, KEYEVENTF_KEYUP, KEYEVENTF_UNICODE = 0x1, 0x2, 0x4
MAGIC = 0x50435753  # marks our own injected input

# --------------------------------------------------------------------------- state


class ActionError(Exception):
    """Something the agent should read and react to (PAUSED, LOCKED, WAIT, bad input)."""


@dataclass
class Monitor:
    index: int
    left: int
    top: int
    width: int
    height: int
    work: tuple  # left, top, right, bottom
    primary: bool
    device: str
    adapter: str

    def contains(self, x: int, y: int) -> bool:
        return self.left <= x < self.left + self.width and self.top <= y < self.top + self.height


class State:
    def __init__(self):
        self.lock = threading.Lock()
        self.control = "none"     # none | agent | paused
        self.reason = ""
        self.last_inject_tick = 0
        self.last_inject_time = 0.0
        self.elements: dict[str, object] = {}   # e1 -> uiautomation control
        self.words: dict[str, tuple] = {}       # t1 -> (screen x, screen y)


STATE = State()

# --------------------------------------------------------------------------- displays


def list_monitors() -> list[Monitor]:
    adapters = {}
    i = 0
    while True:
        dd = DISPLAY_DEVICEW()
        dd.cb = ctypes.sizeof(dd)
        if not EnumDisplayDevicesW(None, i, ctypes.byref(dd), 0):
            break
        adapters[dd.DeviceName] = dd.DeviceString
        i += 1

    found = []

    def cb(hmon, _hdc, _rect, _lp):
        info = MONITORINFOEXW()
        info.cbSize = ctypes.sizeof(info)
        if GetMonitorInfoW(hmon, ctypes.byref(info)):
            r, w = info.rcMonitor, info.rcWork
            found.append(Monitor(0, r.left, r.top, r.right - r.left, r.bottom - r.top,
                                 (w.left, w.top, w.right, w.bottom), bool(info.dwFlags & 1),
                                 info.szDevice, adapters.get(info.szDevice, "")))
        return True

    EnumDisplayMonitors(None, None, MONITORENUMPROC(cb), 0)
    found.sort(key=lambda m: (m.left, m.top))
    for n, m in enumerate(found, 1):
        m.index = n
    return found


def pick_monitor() -> Monitor:
    mons = list_monitors()
    if not mons:
        raise ActionError("No display found.")
    sel = CONFIG.get("monitor", "auto")
    if isinstance(sel, int) or (isinstance(sel, str) and sel.isdigit()):
        n = int(sel)
        if 1 <= n <= len(mons):
            return mons[n - 1]
        raise ActionError(f"Display {n} isn't connected (there are {len(mons)}). Is the stream running?")
    if sel == "auto":
        for m in mons:
            if "virtual" in m.adapter.lower():
                return m
    return next((m for m in mons if m.primary), mons[0])


def shot_size(m: Monitor) -> tuple[int, int]:
    s = min(1.0, MAX_EDGE / max(m.width, m.height), math.sqrt(MAX_PIXELS / (m.width * m.height)))
    return max(1, round(m.width * s)), max(1, round(m.height * s))


def to_screen(m: Monitor, x: float, y: float) -> tuple[int, int]:
    sw, sh = shot_size(m)
    if not (0 <= x < sw and 0 <= y < sh):
        raise ActionError(f"{x:g}, {y:g} is outside the screenshot ({sw}×{sh}).")
    return m.left + int(x * m.width / sw), m.top + int(y * m.height / sh)


def to_shot(m: Monitor, sx: int, sy: int) -> tuple[int, int]:
    sw, sh = shot_size(m)
    return round((sx - m.left) * sw / m.width), round((sy - m.top) * sh / m.height)


# --------------------------------------------------------------------------- guards


def is_locked() -> bool:
    h = OpenInputDesktop(0, False, 0x0001)
    if not h:
        return True  # can't even open it: the secure desktop is up
    try:
        buf = ctypes.create_unicode_buffer(256)
        need = wt.DWORD()
        if not GetUserObjectInformationW(h, 2, buf, ctypes.sizeof(buf), ctypes.byref(need)):
            return False
        return buf.value.lower() != "default"
    finally:
        CloseDesktop(h)


def person_active() -> bool:
    """True when real input (the person, including taps relayed by the stream) arrived in the last 1.5 s."""
    lii = LASTINPUTINFO(ctypes.sizeof(LASTINPUTINFO), 0)
    GetLastInputInfo(ctypes.byref(lii))
    now = GetTickCount()
    if ((now - lii.dwTime) & 0xFFFFFFFF) > 1500:
        return False
    since_ours = (lii.dwTime - STATE.last_inject_tick) & 0xFFFFFFFF
    return 250 < since_ours < 0x80000000


def guard(pointer: bool = False) -> None:
    if is_locked():
        raise ActionError("LOCKED: the PC is locked or showing a secure screen (sign-in, UAC, Ctrl+Alt+Del). "
                          "Only the person can clear it. Check status until it no longer says locked.")
    if STATE.control == "paused":
        raise ActionError("PAUSED: the person paused you. Stop and wait; check status until it says you have control.")
    if STATE.control != "agent":
        raise ActionError("You don't have control. Call take_control first.")
    if pointer and person_active():
        raise ActionError("WAIT: the person is using the pointer or keyboard right now. Try again in a moment.")


# --------------------------------------------------------------------------- input


def _sent() -> None:
    STATE.last_inject_tick = GetTickCount()
    STATE.last_inject_time = time.monotonic()


def _send(*inputs: INPUT) -> None:
    arr = (INPUT * len(inputs))(*inputs)
    n = SendInput(len(inputs), arr, ctypes.sizeof(INPUT))
    _sent()
    if n != len(inputs):
        raise ActionError("Windows blocked the input. An app running as administrator may be in front; "
                          "start PC Workspace as administrator to control it.")


def _mouse(flags: int, data: int = 0) -> INPUT:
    i = INPUT(type=INPUT_MOUSE)
    i.u.mi = MOUSEINPUT(0, 0, data & 0xFFFFFFFF, flags, 0, MAGIC)
    return i


def _kbd(vk: int = 0, scan: int = 0, flags: int = 0) -> INPUT:
    i = INPUT(type=INPUT_KEYBOARD)
    i.u.ki = KEYBDINPUT(vk, scan, flags, 0, MAGIC)
    return i


def _cursor(x: int, y: int) -> None:
    SetCursorPos(x, y)
    _sent()


def mouse_click(x: int, y: int, button: str = "left", count: int = 1) -> None:
    down, up = MOUSEEVENTF[button]
    _cursor(x, y)
    time.sleep(0.03)
    for n in range(count):
        _send(_mouse(down), _mouse(up))
        if n + 1 < count:
            time.sleep(0.06)


def mouse_scroll(x: int, y: int, dx: float, dy: float) -> None:
    _cursor(x, y)
    time.sleep(0.02)
    if dy:
        _send(_mouse(MOUSEEVENTF_WHEEL, int(-dy * 3)))   # 120 per notch ≈ 40 px
    if dx:
        _send(_mouse(MOUSEEVENTF_HWHEEL, int(dx * 3)))


def mouse_drag(x: int, y: int, tx: int, ty: int) -> None:
    down, up = MOUSEEVENTF["left"]
    _cursor(x, y)
    time.sleep(0.05)
    _send(_mouse(down))
    steps = 20
    for n in range(1, steps + 1):
        _cursor(round(x + (tx - x) * n / steps), round(y + (ty - y) * n / steps))
        time.sleep(0.015)
    time.sleep(0.05)
    _send(_mouse(up))


VK_NAMES = {
    "return": 0x0D, "enter": 0x0D, "escape": 0x1B, "esc": 0x1B, "tab": 0x09, "space": 0x20,
    "backspace": 0x08, "delete": 0x2E, "del": 0x2E, "forward_delete": 0x2E, "insert": 0x2D,
    "left": 0x25, "up": 0x26, "right": 0x27, "down": 0x28, "home": 0x24, "end": 0x23,
    "pageup": 0x21, "page_up": 0x21, "pagedown": 0x22, "page_down": 0x22,
    "capslock": 0x14, "printscreen": 0x2C, "menu": 0x5D, "apps": 0x5D,
    "volumeup": 0xAF, "volumedown": 0xAE, "mute": 0xAD, "playpause": 0xB3,
}
EXTENDED = {0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E, 0x5B, 0x5C, 0x5D}
MODIFIERS = {
    "ctrl": 0x11, "control": 0x11, "cmd": 0x11, "command": 0x11,   # Mac habits map to Ctrl
    "shift": 0x10, "alt": 0x12, "option": 0x12, "opt": 0x12,
    "win": 0x5B, "windows": 0x5B, "super": 0x5B, "meta": 0x5B,
}


def _vk_for(name: str) -> tuple[int, bool]:
    """Virtual key for a key name, and whether it needs Shift."""
    if name in VK_NAMES:
        return VK_NAMES[name], False
    if len(name) > 1 and name[0] == "f" and name[1:].isdigit() and 1 <= int(name[1:]) <= 24:
        return 0x6F + int(name[1:]), False
    if len(name) == 1:
        if name.isalnum() and name.isascii():
            return ord(name.upper()), False
        r = VkKeyScanW(name)
        if r != -1:
            return r & 0xFF, bool((r >> 8) & 1)
    raise ActionError(f'Unknown key "{name}".')


def press_keys(keys: str, repeat: int = 1) -> None:
    spec = keys.strip().lower().replace(" ", "")
    parts = spec.split("+")
    if spec.endswith("++"):
        parts = parts[:-2] + ["+"]
    mods, main = [], None
    for p in parts:
        if p in MODIFIERS:
            mods.append(MODIFIERS[p])
        elif main is None and p:
            main = p
        else:
            raise ActionError(f'Can\'t read "{keys}". Use e.g. "ctrl+s" or "alt+f4".')
    vk, needs_shift = _vk_for(main) if main else (None, False)
    if needs_shift and 0x10 not in mods:
        mods.append(0x10)

    def ev(code, up=False):
        flags = (KEYEVENTF_KEYUP if up else 0) | (KEYEVENTF_EXTENDEDKEY if code in EXTENDED else 0)
        return _kbd(vk=code, flags=flags)

    for _ in range(max(1, min(repeat, 100))):
        seq = [ev(m) for m in mods]
        if vk is not None:
            seq += [ev(vk), ev(vk, True)]
        seq += [ev(m, True) for m in reversed(mods)]
        _send(*seq)
        time.sleep(0.02)


def type_text(text: str) -> None:
    for ch in text.replace("\r\n", "\n"):
        if ch == "\n":
            _send(_kbd(0x0D), _kbd(0x0D, flags=KEYEVENTF_KEYUP))
        elif ch == "\t":
            _send(_kbd(0x09), _kbd(0x09, flags=KEYEVENTF_KEYUP))
        else:
            units = ch.encode("utf-16-le")
            seq = []
            for k in range(0, len(units), 2):
                code = int.from_bytes(units[k:k + 2], "little")
                seq += [_kbd(scan=code, flags=KEYEVENTF_UNICODE),
                        _kbd(scan=code, flags=KEYEVENTF_UNICODE | KEYEVENTF_KEYUP)]
            _send(*seq)
        time.sleep(0.004)


# --------------------------------------------------------------------------- windows


def _window_title(hwnd) -> str:
    n = GetWindowTextLengthW(hwnd)
    buf = ctypes.create_unicode_buffer(n + 1)
    GetWindowTextW(hwnd, buf, n + 1)
    return buf.value


def _cloaked(hwnd) -> bool:
    v = wt.DWORD()
    return DwmGetWindowAttribute(hwnd, 14, ctypes.byref(v), ctypes.sizeof(v)) == 0 and v.value != 0


def _pid(hwnd) -> int:
    pid = wt.DWORD()
    GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    return pid.value


def visible_windows() -> list:
    out = []

    def cb(hwnd, _lp):
        if IsWindowVisible(hwnd) and GetWindowTextLengthW(hwnd) > 0 and not _cloaked(hwnd):
            out.append(hwnd)
        return True

    EnumWindows(WNDENUMPROC(cb), 0)
    return out


def frontmost() -> str:
    hwnd = GetForegroundWindow()
    if not hwnd:
        return "none"
    try:
        name = psutil.Process(_pid(hwnd)).name()
    except Exception:
        name = "?"
    return f'{name} — "{_window_title(hwnd)}"'


def fill_monitor(hwnd, m: Monitor) -> None:
    ShowWindow(hwnd, 9)  # SW_RESTORE
    l, t, r, b = m.work
    SetWindowPos(hwnd, None, l, t, r - l, b - t, 0x0004 | 0x0040)  # NOZORDER | SHOWWINDOW
    ShowWindow(hwnd, 3)  # SW_MAXIMIZE
    _send(_kbd(0x12), _kbd(0x12, flags=KEYEVENTF_KEYUP))  # lets SetForegroundWindow through
    SetForegroundWindow(hwnd)


# --------------------------------------------------------------------------- open

BLOCKED_EXT = {".exe", ".bat", ".cmd", ".com", ".ps1", ".psm1", ".vbs", ".vbe", ".js", ".jse", ".wsf",
               ".wsh", ".msi", ".msp", ".msix", ".appx", ".lnk", ".scr", ".pif", ".reg", ".hta", ".cpl",
               ".appref-ms", ".url", ".jar", ".sys", ".dll", ".inf"}
PROTECTED = ("cmd", "command prompt", "powershell", "pwsh", "terminal", "wt.exe", "regedit", "registry",
             "task manager", "taskmgr", "settings", "control panel", "mmc", "services", "group policy",
             "windows security", "credential", "password", "1password", "bitwarden", "keepass",
             "lastpass", "dashlane", "keeper")

_start_apps: tuple[float, list] = (0.0, [])


def start_apps() -> list[dict]:
    global _start_apps
    if time.monotonic() - _start_apps[0] < 120:
        return _start_apps[1]
    r = subprocess.run(["powershell", "-NoProfile", "-Command", "Get-StartApps | ConvertTo-Json -Compress"],
                       capture_output=True, text=True, timeout=20, creationflags=0x08000000)
    apps = json.loads(r.stdout or "[]")
    if isinstance(apps, dict):
        apps = [apps]
    _start_apps = (time.monotonic(), apps)
    return apps


def resolve_app(name: str) -> tuple[str, str]:
    """(target ShellExecute can open, display name)."""
    n = name.strip()
    for cand in (n, n + ".exe"):
        p = shutil.which(cand)
        if p:
            return p, os.path.basename(p)
        for hive in (winreg.HKEY_CURRENT_USER, winreg.HKEY_LOCAL_MACHINE):
            try:
                with winreg.OpenKey(hive, r"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths" + "\\" + cand) as k:
                    p = winreg.QueryValue(k, None)
                    if p:
                        return p.strip('"'), cand
            except OSError:
                pass
    low = n.lower()
    apps = start_apps()
    for test in (lambda a: a.lower() == low, lambda a: a.lower().startswith(low), lambda a: low in a.lower()):
        for a in apps:
            if test(a.get("Name", "")):
                return "shell:AppsFolder\\" + a["AppID"], a["Name"]
    near = [a["Name"] for a in apps if any(w in a.get("Name", "").lower() for w in low.split())][:8]
    raise ActionError(f'No app called "{name}".' + (f" Close matches: {', '.join(near)}" if near else ""))


def is_protected(*names: str) -> bool:
    for s in names:
        s = s.lower()
        if os.path.splitext(os.path.basename(s))[0] in ("cmd", "wt", "mmc"):
            return True
        if any(p in s for p in PROTECTED if len(p) > 3):
            return True
    return False


# --------------------------------------------------------------------------- UI (banner + prompts)


class UI:
    def __init__(self):
        self.q: queue.Queue = queue.Queue()
        threading.Thread(target=self._run, name="ui", daemon=True).start()

    def ask(self, title: str, body: str, always: bool) -> str:
        ev, box = threading.Event(), {}
        self.q.put((title, body, always, ev, box))
        ev.wait(70)
        return box.get("answer", "timeout")

    def _run(self):
        import tkinter as tk
        self.tk = tk
        root = tk.Tk()
        root.withdraw()
        self.root = root
        bg = "#1f1f24"
        b = tk.Toplevel(root)
        b.overrideredirect(True)
        b.attributes("-topmost", True)
        b.attributes("-alpha", 0.92)
        b.configure(bg=bg)
        self.label = tk.Label(b, text="", fg="white", bg=bg, font=("Segoe UI", 10))
        self.label.pack(side="left", padx=(12, 8), pady=6)
        btn = dict(relief="flat", bg="#3a3a44", fg="white", activebackground="#55555f",
                   activeforeground="white", font=("Segoe UI", 9), padx=10, bd=0)
        self.pause_btn = tk.Button(b, text="Pause", command=toggle_pause, **btn)
        self.pause_btn.pack(side="left", padx=4, pady=6)
        tk.Button(b, text="Stop", command=lambda: revoke("the person pressed Stop"), **btn).pack(
            side="left", padx=(4, 10), pady=6)
        b.withdraw()
        self.banner, self.shown, self.styled = b, False, False
        root.after(100, self._tick)
        root.mainloop()

    def _no_activate(self, win):
        hwnd = GetParent(win.winfo_id()) or win.winfo_id()
        ex = GetWindowLongPtrW(hwnd, -20)
        SetWindowLongPtrW(hwnd, -20, ex | 0x08000000 | 0x80)  # NOACTIVATE | TOOLWINDOW

    def _tick(self):
        try:
            while True:
                self._prompt(*self.q.get_nowait())
        except queue.Empty:
            pass
        try:
            self._update_banner()
        except Exception as e:  # never let the UI loop die
            log(f"banner: {e}")
        self.root.after(250, self._tick)

    def _update_banner(self):
        want = STATE.control in ("agent", "paused")
        if not want:
            if self.shown:
                self.banner.withdraw()
                self.shown = False
            return
        paused = STATE.control == "paused"
        self.label.config(text="Claude is paused" if paused else "Claude is using this display")
        self.pause_btn.config(text="Resume" if paused else "Pause")
        m = pick_monitor()
        self.banner.update_idletasks()
        w, h = self.banner.winfo_reqwidth(), self.banner.winfo_reqheight()
        x, y = m.work[2] - w - 16, m.work[3] - h - 16
        self.banner.geometry(f"+{x}+{y}")
        if not self.shown:
            self.banner.deiconify()
            self.shown = True
            if not self.styled:
                self._no_activate(self.banner)
                self.styled = True
        self.banner.lift()

    def _prompt(self, title, body, always, ev, box):
        tk = self.tk
        d = tk.Toplevel(self.root)
        d.title(title)
        d.attributes("-topmost", True)
        d.resizable(False, False)
        tk.Label(d, text=title, font=("Segoe UI Semibold", 12)).pack(padx=24, pady=(18, 4))
        tk.Label(d, text=body, font=("Segoe UI", 10), wraplength=420, justify="center").pack(padx=24, pady=(0, 14))
        row = tk.Frame(d)
        row.pack(pady=(0, 18))

        def done(answer):
            if "answer" not in box:
                box["answer"] = answer
                ev.set()
            d.destroy()

        tk.Button(row, text="Allow", width=12, command=lambda: done("allow")).pack(side="left", padx=4)
        if always:
            tk.Button(row, text="Always allow", width=12, command=lambda: done("always")).pack(side="left", padx=4)
        tk.Button(row, text="Deny", width=12, command=lambda: done("deny")).pack(side="left", padx=4)
        d.protocol("WM_DELETE_WINDOW", lambda: done("deny"))
        d.after(60_000, lambda: done("timeout"))
        try:
            m = pick_monitor()
            d.update_idletasks()
            d.geometry(f"+{m.left + (m.width - d.winfo_reqwidth()) // 2}+{m.top + (m.height - d.winfo_reqheight()) // 3}")
        except Exception:
            pass
        d.lift()
        d.focus_force()


UI_: Optional[UI] = None


def toggle_pause():
    with STATE.lock:
        if STATE.control == "agent":
            STATE.control = "paused"
            log("paused by the person")
        elif STATE.control == "paused":
            STATE.control = "agent"
            log("resumed by the person")


def revoke(why: str):
    with STATE.lock:
        if STATE.control != "none":
            STATE.control = "none"
            STATE.elements.clear()
            STATE.words.clear()
            log(f"control ended: {why}")


def hotkey_loop():
    # Ctrl+Alt+P pauses / resumes from the PC's keyboard or the stream.
    if not RegisterHotKey(None, 1, 0x0001 | 0x0002 | 0x4000, ord("P")):
        log("Ctrl+Alt+P is taken by another app; use the banner's Pause button.")
        return
    msg = wt.MSG()
    while GetMessageW(ctypes.byref(msg), None, 0, 0) > 0:
        if msg.message == 0x0312:
            toggle_pause()


# --------------------------------------------------------------------------- worker thread

_tls = threading.local()


def _init_worker():
    _tls.uia = auto.UIAutomationInitializerInThread()
    _tls.sct = mss.mss()


WORKER = ThreadPoolExecutor(1, thread_name_prefix="worker", initializer=_init_worker)


async def run(fn, *args):
    return await asyncio.get_running_loop().run_in_executor(WORKER, fn, *args)


# --------------------------------------------------------------------------- actions (worker thread)


def settle():
    left = 0.35 - (time.monotonic() - STATE.last_inject_time)
    if left > 0:
        time.sleep(left)


def capture(m: Monitor) -> Image.Image:
    shot = _tls.sct.grab({"left": m.left, "top": m.top, "width": m.width, "height": m.height})
    return Image.frombytes("RGB", shot.size, shot.bgra, "raw", "BGRX")


def ocr(img: Image.Image, m: Monitor) -> Optional[list]:
    try:
        import winocr
    except ImportError:
        return None
    res = winocr.recognize_pil(img, CONFIG.get("ocr_lang", "en"))
    if inspect.isawaitable(res):
        async def _wait(a):
            return await a
        res = asyncio.run(_wait(res))

    def get(o, k):
        return o.get(k) if isinstance(o, dict) else getattr(o, k, None)

    words = []
    for line in get(res, "lines") or []:
        for w in get(line, "words") or []:
            br = get(w, "bounding_rect")
            x, y, wd, ht = (get(br, k) for k in ("x", "y", "width", "height"))
            words.append((get(w, "text"), m.left + int(x + wd / 2), m.top + int(y + ht / 2)))
    return words


def do_see(text: bool):
    guard()
    settle()
    m = pick_monitor()
    full = capture(m)
    sw, sh = shot_size(m)
    img = full.resize((sw, sh), Image.LANCZOS) if (sw, sh) != full.size else full
    buf = io.BytesIO()
    img.save(buf, "PNG")
    notes = f"Display {m.index} ({m.width}×{m.height}); screenshot is {sw}×{sh} — use these pixels."
    if text:
        words = ocr(full, m)
        if words is None:
            notes += "\nText on screen isn't available: run `pip install winocr` on the PC."
        else:
            STATE.words.clear()
            lines = []
            for n, (w, sx, sy) in enumerate(words, 1):
                STATE.words[f"t{n}"] = (sx, sy)
                x, y = to_shot(m, sx, sy)
                lines.append(f't{n} "{w}" {x},{y}')
            notes += "\nWords on screen:\n" + ("\n".join(lines) if lines else "(none found)")
    return buf.getvalue(), notes


INTERACTIVE = {"ButtonControl", "EditControl", "HyperlinkControl", "CheckBoxControl", "RadioButtonControl",
               "ComboBoxControl", "ListItemControl", "MenuItemControl", "TabItemControl", "TreeItemControl",
               "SliderControl", "SplitButtonControl", "SpinnerControl", "DataItemControl", "MenuBarControl"}


def do_elements(query: Optional[str], limit: int) -> str:
    guard()
    settle()
    m = pick_monitor()
    words = [w for w in (query or "").lower().split() if w]
    STATE.elements.clear()
    out, n, deadline = [], 0, time.monotonic() + 6
    for win in auto.GetRootControl().GetChildren():
        try:
            hwnd = win.NativeWindowHandle
            r = win.BoundingRectangle
            if not hwnd or IsIconic(hwnd) or _cloaked(hwnd) or not IsWindowVisible(hwnd):
                continue
            if not m.contains((r.left + r.right) // 2, (r.top + r.bottom) // 2):
                continue
        except Exception:
            continue
        header_done = False
        for c, _depth in auto.WalkControl(win, includeTop=False, maxDepth=30):
            if n >= limit or time.monotonic() > deadline:
                break
            try:
                if c.ControlTypeName not in INTERACTIVE or c.IsOffscreen:
                    continue
                cr = c.BoundingRectangle
                if cr.right - cr.left <= 1 or cr.bottom - cr.top <= 1:
                    continue
                cx, cy = (cr.left + cr.right) // 2, (cr.top + cr.bottom) // 2
                if not m.contains(cx, cy):
                    continue
                label = (c.Name or "").strip().replace("\n", " ")[:80]
                role = c.ControlTypeName[:-7].lower()
                if words and not all(w in f"{label} {role}".lower() for w in words):
                    continue
            except Exception:
                continue
            if not header_done:
                out.append(f'— window "{win.Name}"')
                header_done = True
            n += 1
            eid = f"e{n}"
            STATE.elements[eid] = c
            x, y = to_shot(m, cx, cy)
            sw, _ = shot_size(m)
            k = sw / m.width
            out.append(f'{eid} {role} "{label}" at {x},{y} ({round((cr.right - cr.left) * k)}×{round((cr.bottom - cr.top) * k)})')
        if n >= limit or time.monotonic() > deadline:
            break
    if not out:
        return "No controls found on this display. For apps that draw their own controls, use see with text: true."
    if time.monotonic() > deadline:
        out.append("(stopped early: this app has a very large control tree; narrow it with query)")
    return "\n".join(out)


def resolve_target(m: Monitor, x, y, element) -> tuple[int, int]:
    if element:
        if element in STATE.words:
            return STATE.words[element]
        c = STATE.elements.get(element)
        if c is None:
            raise ActionError(f"{element} isn't known. Call elements (or see with text: true) again.")
        try:
            r = c.BoundingRectangle
            cx, cy = (r.left + r.right) // 2, (r.top + r.bottom) // 2
        except Exception:
            raise ActionError(f"{element} is gone. Call elements again.")
        if r.right - r.left <= 0 or not m.contains(cx, cy):
            raise ActionError(f"{element} isn't on this display any more. Call elements again.")
        return cx, cy
    if x is None or y is None:
        raise ActionError("Give x and y, or element.")
    return to_screen(m, x, y)


def do_click(x=None, y=None, element=None, button="left", count=1) -> str:
    guard(pointer=True)
    m = pick_monitor()
    sx, sy = resolve_target(m, x, y, element)
    mouse_click(sx, sy, button or "left", max(1, min(int(count or 1), 3)))
    return "ok"


def do_type(text: str) -> str:
    guard(pointer=True)
    type_text(text)
    return "ok"


def do_key(keys: str, repeat: int = 1) -> str:
    guard(pointer=True)
    press_keys(keys, repeat or 1)
    return "ok"


def do_scroll(x, y, dx, dy) -> str:
    guard(pointer=True)
    m = pick_monitor()
    sx, sy = to_screen(m, x, y)
    mouse_scroll(sx, sy, dx or 0, dy or 0)
    return "ok"


def do_drag(x, y, tx, ty) -> str:
    guard(pointer=True)
    m = pick_monitor()
    a, b = to_screen(m, x, y)
    c, d = to_screen(m, tx, ty)
    mouse_drag(a, b, c, d)
    return "ok"


def do_move(x, y) -> str:
    guard(pointer=True)
    m = pick_monitor()
    _cursor(*to_screen(m, x, y))
    return "ok"


def do_open(app, path, url, approve) -> str:
    guard()
    m = pick_monitor()
    params, target, shown = None, None, None
    if url:
        if not url.lower().startswith(("http://", "https://")):
            raise ActionError("url must start with http:// or https://")
        params = url
    if path:
        p = os.path.abspath(os.path.expandvars(os.path.expanduser(path)))
        if not os.path.exists(p):
            raise ActionError(f"{p} doesn't exist.")
        if os.path.splitext(p)[1].lower() in BLOCKED_EXT:
            raise ActionError("Apps, scripts, installers and shortcuts aren't opened by path. Name the app instead.")
        params = f'"{p}"'
    if app:
        target, shown = resolve_app(app)
        if is_protected(app, target, shown) and not approve(f"Claude wants to open {shown}",
                                                           "This app can change the system or holds secrets."):
            raise ActionError(f"The person didn't allow {shown}.")
    elif url:
        target, params, shown = url, None, url
    elif path:
        target, params, shown = params.strip('"'), None, os.path.basename(params.strip('"'))
    else:
        raise ActionError("Give app, path or url.")

    before = set(visible_windows())
    rc = ShellExecuteW(None, "open", target, params, None, 1)
    _sent()
    if (rc or 0) <= 32:
        raise ActionError(f"Windows couldn't open {shown} (error {rc}).")
    deadline = time.monotonic() + 10
    new = None
    while time.monotonic() < deadline and new is None:
        time.sleep(0.3)
        for hwnd in visible_windows():
            if hwnd not in before and _pid(hwnd) != os.getpid():
                new = hwnd
                break
    if new is None:
        return f"Opened {shown}. No new window appeared (it may have gone to a window that was already open); look with see."
    time.sleep(0.4)
    fill_monitor(new, m)
    return f'Opened {shown} in "{_window_title(new)}", filling display {m.index}. Look with see next.'


# --------------------------------------------------------------------------- MCP server

INSTRUCTIONS = """Tools for a Windows PC display that the person watches (usually streamed to their iPhone or iPad).
Call take_control before see, open, click, move, drag, scroll, type, key or the clipboard: the person is asked
to allow it first unless they chose Always allow. They can pause you from a banner or with Ctrl+Alt+P: a PAUSED
answer means stop and wait until status shows you may continue; LOCKED means the PC is locked or showing a
secure screen (only the person can clear it); WAIT means they are using the pointer right now (Windows has one
pointer, so you share it), so try again shortly. Coordinates are in the pixel space of the latest see
screenshot, origin top-left. To go faster, elements lists controls with ids that click takes instead of
coordinates, and act runs several clicks, typing and keys in one call. Shortcuts use Windows keys: ctrl, alt,
shift, win (cmd and option are read as ctrl and alt)."""


class Step(BaseModel):
    action: Literal["click", "double_click", "right_click", "type", "key", "wait"]
    x: Optional[float] = None
    y: Optional[float] = None
    element: Optional[str] = None
    button: Optional[Literal["left", "right"]] = None
    count: Optional[int] = None
    text: Optional[str] = None
    keys: Optional[str] = None
    repeat: Optional[int] = None
    ms: Optional[int] = None


def build_server(host: str, port: int) -> FastMCP:
    mcp = FastMCP("pcworkspace", instructions=INSTRUCTIONS, host=host, port=port)

    def approve(title: str, body: str) -> bool:
        return UI_.ask(title, body, False) == "allow"

    @mcp.tool()
    async def take_control(reason: str = "") -> str:
        """Take the keyboard and pointer of the PC's display, to see it and act on it. The person is asked first
        (on that display) with your reason unless they chose Always allow, and has up to a minute to answer;
        then a banner shows while you work and they can pause or stop you at any time."""
        if is_locked():
            return "LOCKED: the PC is locked. Only the person can unlock it; check status until it no longer says locked."
        if STATE.control == "agent":
            return "You already have control."
        if STATE.control == "paused":
            return "PAUSED: the person paused you. Wait until status says you have control."
        if CONFIG.get("always_allow"):
            answer = "allow"
        else:
            answer = await asyncio.to_thread(
                UI_.ask, "Claude wants to control this PC", reason or "No reason given.", True)
        if answer == "always":
            CONFIG["always_allow"] = True
            save_config(CONFIG)
        if answer in ("allow", "always"):
            with STATE.lock:
                STATE.control, STATE.reason = "agent", reason
            log(f"control given: {reason}")
            m = pick_monitor()
            sw, sh = shot_size(m)
            return f"You have control of display {m.index} ({m.width}×{m.height}); screenshots are {sw}×{sh}."
        return "The person didn't answer in time." if answer == "timeout" else "The person declined."

    @mcp.tool()
    async def release_control(summary: str = "") -> str:
        """Give the keyboard and pointer back to the person."""
        revoke(f"released by Claude: {summary}")
        return "Control released."

    @mcp.tool()
    async def status() -> str:
        """Who has control (you, the person, or paused), whether the PC is locked, the display size and screenshot
        pixel space, the frontmost app and the pointer position. Before you have control, only whether the PC is
        locked and whether you may ask for control now."""
        locked = is_locked()
        if STATE.control == "none":
            return f"Locked: {'yes' if locked else 'no'}. You don't have control; " + (
                "wait for the person to unlock." if locked else "you may ask with take_control.")
        m = pick_monitor()
        sw, sh = shot_size(m)
        pt = wt.POINT()
        GetCursorPos(ctypes.byref(pt))
        where = "%d,%d" % to_shot(m, pt.x, pt.y) if m.contains(pt.x, pt.y) else "off this display"
        who = "you" if STATE.control == "agent" else "paused (wait)"
        return "\n".join([
            f"Control: {who}", f"Locked: {'yes' if locked else 'no'}",
            f"Display {m.index}: {m.width}×{m.height} ({m.adapter or m.device}); screenshot space {sw}×{sh}",
            f"Frontmost: {frontmost()}", f"Pointer: {where}",
            f"Person active now: {'yes' if person_active() else 'no'}",
        ])

    @mcp.tool()
    async def see(text: bool = False):
        """Screenshot of the display, as PNG. Use its pixel coordinates for click, move, drag and scroll. It waits a
        moment after your last input; look again if a change is missing. With text: true it also lists the words
        on screen, each with an id (t1...) and its middle, which click and act take as element."""
        png, notes = await run(do_see, text)
        return [MCPImage(data=png, format="png"), notes]

    @mcp.tool()
    async def elements(query: Optional[str] = None, limit: int = 150) -> str:
        """List the controls in windows on this display (buttons, fields, links, checkboxes, tabs, menus) from
        Windows UI Automation: each with an id (e1...), its role, label, and middle and size in see's pixels.
        Pass an id as element to click or an act step; the click goes where it is now. query narrows to labels
        with those words. Apps that draw their own controls list little: use see with text: true there."""
        return await run(do_elements, query, max(1, min(limit, 500)))

    @mcp.tool()
    async def click(x: Optional[float] = None, y: Optional[float] = None, element: Optional[str] = None,
                    button: Literal["left", "right"] = "left", count: Literal[1, 2, 3] = 1) -> str:
        """Click at x, y (pixels of the latest see screenshot), or on an element id from elements (e12) or see's
        words (t3). count 2 is a double click. Several clicks you know from one look go faster in one act call."""
        return await run(do_click, x, y, element, button, count)

    @mcp.tool()
    async def type(text: str) -> str:  # noqa: A001 - tool name mirrors Yosei
        """Type text into the focused field (newline presses Enter, tab presses Tab)."""
        return await run(do_type, text)

    @mcp.tool()
    async def key(keys: str, repeat: int = 1) -> str:
        """Press a key or shortcut, e.g. "enter", "escape", "ctrl+s", "ctrl+shift+t", "alt+f4", "win+d", "left",
        "f5", "backspace", "delete" (forward delete). Modifiers: ctrl, shift, alt, win."""
        return await run(do_key, keys, repeat)

    @mcp.tool()
    async def scroll(x: float, y: float, dx: float = 0, dy: float = 0) -> str:
        """Scroll at x, y. dy > 0 scrolls down (reveals content further down), dx > 0 scrolls right; in pixels."""
        return await run(do_scroll, x, y, dx, dy)

    @mcp.tool()
    async def drag(x: float, y: float, toX: float, toY: float) -> str:
        """Press at x, y, drag to toX, toY and release, e.g. to move or resize a window."""
        return await run(do_drag, x, y, toX, toY)

    @mcp.tool()
    async def move(x: float, y: float) -> str:
        """Move the pointer to x, y (hover)."""
        return await run(do_move, x, y)

    @mcp.tool()
    async def open(app: Optional[str] = None, path: Optional[str] = None, url: Optional[str] = None) -> str:  # noqa: A001
        """Open an app by name (e.g. "Notepad", "Google Chrome", "Calculator"), a web page (http/https), or a
        document or folder on this PC (starting with C:\\, ~\\ or %USERPROFILE%), in the app you name or its default.
        Apps, scripts, installers and shortcuts are not opened by path. Its new window is moved to this display
        and fills it. A protected app (a shell, Settings, Task Manager, a password manager) asks the person first."""
        return await run(do_open, app, path, url, approve)

    @mcp.tool()
    async def clipboard_get() -> str:
        """Read the PC clipboard (text)."""
        await run(guard)
        return pyperclip.paste() or "(the clipboard has no text)"

    @mcp.tool()
    async def clipboard_set(text: str) -> str:
        """Put text on the PC clipboard."""
        await run(guard)
        pyperclip.copy(text)
        return "ok"

    @mcp.tool()
    async def canvas(width: Optional[int] = None, height: Optional[int] = None) -> str:
        """Reports the display size. Resizing isn't done here: the stream sizes its virtual display to the
        device, so change the resolution in the streaming app instead."""
        m = pick_monitor()
        sw, sh = shot_size(m)
        msg = f"Display {m.index}: {m.width}×{m.height}; screenshot space {sw}×{sh}."
        if width or height:
            msg += " Resizing isn't supported; ask the person to change the stream's resolution."
        return msg

    @mcp.tool()
    async def act(steps: list[Step], see: bool = False, text: bool = False):
        """Run several steps in one call, in order: click (x and y, or element), double_click, right_click, type,
        key and wait. The first that can't (PAUSED, WAIT, LOCKED, an element that's gone) stops the rest, and the
        answer says which step stopped. see: true adds a screenshot after the last step (text: true adds its
        words). At most 64 steps; waits up to 5 s each, 15 s in all."""
        return await run(do_act, steps, see, text)

    return mcp


def do_act(steps: list, want_see: bool, text: bool):
    if len(steps) > 64:
        raise ActionError("At most 64 steps.")
    waited, done = 0, 0
    report = None
    for n, s in enumerate(steps, 1):
        try:
            a = s.action
            if a == "wait":
                ms = max(0, min(int(s.ms or 0), 5000, 15000 - waited))
                waited += ms
                time.sleep(ms / 1000)
            elif a in ("click", "double_click", "right_click"):
                do_click(s.x, s.y, s.element,
                         "right" if a == "right_click" else (s.button or "left"),
                         2 if a == "double_click" else (s.count or 1))
                time.sleep(0.05)
            elif a == "type":
                do_type(s.text or "")
            elif a == "key":
                do_key(s.keys or "", s.repeat or 1)
            done += 1
        except ActionError as e:
            report = f"Ran {done} of {len(steps)} steps; step {n} ({s.action}) stopped: {e}"
            break
    report = report or f"Ran all {len(steps)} steps."
    if want_see and done == len(steps):
        png, notes = do_see(text)
        return [MCPImage(data=png, format="png"), report + "\n" + notes]
    return report


class BearerAuth:
    """Rejects any HTTP request without the right Authorization: Bearer token."""

    def __init__(self, app, token: str):
        self.app, self.expected = app, f"Bearer {token}".encode()

    async def __call__(self, scope, receive, send):
        if scope["type"] == "http":
            got = dict(scope.get("headers") or []).get(b"authorization", b"")
            if not hmac.compare_digest(got, self.expected):
                await send({"type": "http.response.start", "status": 401,
                            "headers": [(b"content-type", b"text/plain")]})
                await send({"type": "http.response.body", "body": b"unauthorized"})
                return
        await self.app(scope, receive, send)


def tailscale_ip() -> Optional[str]:
    exe = shutil.which("tailscale") or r"C:\Program Files\Tailscale\tailscale.exe"
    try:
        r = subprocess.run([exe, "ip", "-4"], capture_output=True, text=True, timeout=5, creationflags=0x08000000)
        ip = r.stdout.strip().splitlines()[0] if r.returncode == 0 and r.stdout.strip() else None
        return ip
    except Exception:
        return None


def main():
    global CONFIG, UI_
    ap = argparse.ArgumentParser(description="PC Workspace MCP server")
    ap.add_argument("--list-monitors", action="store_true", help="list displays and exit")
    ap.add_argument("--monitor", help='display to use: "auto", "primary" or a number (saved)')
    ap.add_argument("--reset-token", action="store_true", help="make a new access token (saved)")
    ap.add_argument("--reset-always-allow", action="store_true", help="ask again before giving control")
    args = ap.parse_args()

    CONFIG = load_config()
    if args.list_monitors:
        chosen = pick_monitor()
        for m in list_monitors():
            mark = "  <- used" if m.device == chosen.device else ""
            print(f"{m.index}: {m.width}x{m.height} at {m.left},{m.top}  {m.adapter or m.device}"
                  f"{' (primary)' if m.primary else ''}{mark}")
        return
    if args.monitor:
        CONFIG["monitor"] = int(args.monitor) if args.monitor.isdigit() else args.monitor
    if args.reset_token:
        CONFIG["token"] = secrets.token_urlsafe(32)
    if args.reset_always_allow:
        CONFIG["always_allow"] = False
    save_config(CONFIG)

    host = CONFIG["host"]
    if host == "tailscale":
        host = tailscale_ip()
        if not host:
            log("Tailscale isn't running, so listening on this PC only (127.0.0.1). Start Tailscale and restart.")
            host = "127.0.0.1"
    port = int(CONFIG["port"])

    UI_ = UI()
    threading.Thread(target=hotkey_loop, name="hotkey", daemon=True).start()
    server = build_server(host, port)
    app = BearerAuth(server.streamable_http_app(), CONFIG["token"])

    m = pick_monitor()
    log(f"PC Workspace on http://{host}:{port}/mcp — controlling display {m.index} ({m.width}x{m.height}, {m.adapter or m.device})")
    print("\nOn your Mac, add it to Claude Code with:\n")
    print(f'  claude mcp add --transport http --scope user pcworkspace http://{host}:{port}/mcp '
          f'--header "Authorization: Bearer {CONFIG["token"]}"\n')
    print("Ctrl+Alt+P pauses Claude. Ctrl+C here stops the server.\n")
    uvicorn.run(app, host=host, port=port, log_level="warning")


if __name__ == "__main__":
    main()
