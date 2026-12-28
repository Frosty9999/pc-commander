#!/usr/bin/env python3
"""
PC Commander agent.

Runs on the Windows PC and serves stats, downloads and a small set of
whitelisted actions over HTTP. The iPhone app talks to it over Tailscale
(or LAN).

Standard library only. psutil is used when installed but is optional.

Run:  python pc_commander_server.py
"""

import base64
import ctypes
import hmac
import json
import os
import platform
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

try:
    import psutil  # type: ignore
except Exception:
    psutil = None

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
CONFIG_PATH = os.path.join(BASE_DIR, "config.json")

DEFAULT_CONFIG = {
    "port": 8765,
    "token": "",
    # Folders watched for files that are still being written.
    "download_dirs": [
        os.path.join(os.path.expanduser("~"), "Downloads"),
    ],
    # Optional qBittorrent WebUI. Leave url empty to disable.
    "qbittorrent": {
        "url": "",
        "username": "",
        "password": "",
    },
    # MAC address of this PC's network adapter, used by the phone to send a
    # Wake-on-LAN packet when the PC is asleep or off, e.g. "AA:BB:CC:DD:EE:FF".
    "mac_address": "",
    # Folders the phone may browse and download from. Default: the user's home folder.
    "file_roots": [os.path.expanduser("~")],
    # Apps the phone may launch: display name -> executable path.
    "apps": {},
    # Commands the phone may run: display name -> command line.
    # Anything not listed here cannot be run.
    "commands": {},
}

IS_WINDOWS = sys.platform == "win32"


# --------------------------------------------------------------------------
# Config
# --------------------------------------------------------------------------

def load_config():
    if not os.path.exists(CONFIG_PATH):
        cfg = json.loads(json.dumps(DEFAULT_CONFIG))
        cfg["token"] = secrets.token_urlsafe(24)
        with open(CONFIG_PATH, "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=2)
        print(f"[setup] Wrote {CONFIG_PATH} with a new pairing token.")
        return cfg

    with open(CONFIG_PATH, "r", encoding="utf-8") as f:
        cfg = json.load(f)

    changed = False
    for key, value in DEFAULT_CONFIG.items():
        if key not in cfg:
            cfg[key] = json.loads(json.dumps(value))
            changed = True
    if not cfg.get("token"):
        cfg["token"] = secrets.token_urlsafe(24)
        changed = True
    if changed:
        with open(CONFIG_PATH, "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=2)
    return cfg


# --------------------------------------------------------------------------
# System stats
# --------------------------------------------------------------------------

class _FILETIME(ctypes.Structure):
    _fields_ = [("dwLowDateTime", ctypes.c_uint32),
                ("dwHighDateTime", ctypes.c_uint32)]


class _MEMORYSTATUSEX(ctypes.Structure):
    _fields_ = [
        ("dwLength", ctypes.c_uint32),
        ("dwMemoryLoad", ctypes.c_uint32),
        ("ullTotalPhys", ctypes.c_uint64),
        ("ullAvailPhys", ctypes.c_uint64),
        ("ullTotalPageFile", ctypes.c_uint64),
        ("ullAvailPageFile", ctypes.c_uint64),
        ("ullTotalVirtual", ctypes.c_uint64),
        ("ullAvailVirtual", ctypes.c_uint64),
        ("ullAvailExtendedVirtual", ctypes.c_uint64),
    ]


def _filetime_to_int(ft):
    return (ft.dwHighDateTime << 32) | ft.dwLowDateTime


class StatsCollector:
    """Keeps the previous sample so CPU and network can be reported as rates."""

    def __init__(self):
        self._lock = threading.Lock()
        self._last_net = None
        self._last_net_time = None
        self._last_cpu = None

    # -- CPU ---------------------------------------------------------------
    def _cpu_percent(self):
        if psutil is not None:
            return psutil.cpu_percent(interval=None)

        if not IS_WINDOWS:
            # Fallback: load average scaled by core count.
            try:
                la = os.getloadavg()[0]
                return min(100.0, la / (os.cpu_count() or 1) * 100.0)
            except Exception:
                return 0.0

        idle, kernel, user = _FILETIME(), _FILETIME(), _FILETIME()
        ctypes.windll.kernel32.GetSystemTimes(
            ctypes.byref(idle), ctypes.byref(kernel), ctypes.byref(user))
        idle_t = _filetime_to_int(idle)
        total_t = _filetime_to_int(kernel) + _filetime_to_int(user)

        with self._lock:
            last = self._last_cpu
            self._last_cpu = (idle_t, total_t)
        if last is None:
            return 0.0
        d_idle = idle_t - last[0]
        d_total = total_t - last[1]
        if d_total <= 0:
            return 0.0
        return max(0.0, min(100.0, (1.0 - d_idle / d_total) * 100.0))

    # -- Memory ------------------------------------------------------------
    def _memory(self):
        if psutil is not None:
            vm = psutil.virtual_memory()
            return vm.used, vm.total

        if IS_WINDOWS:
            st = _MEMORYSTATUSEX()
            st.dwLength = ctypes.sizeof(_MEMORYSTATUSEX)
            ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(st))
            total = st.ullTotalPhys
            return total - st.ullAvailPhys, total

        try:
            with open("/proc/meminfo") as f:
                info = {}
                for line in f:
                    k, _, v = line.partition(":")
                    info[k] = int(v.strip().split()[0]) * 1024
            total = info.get("MemTotal", 0)
            avail = info.get("MemAvailable", info.get("MemFree", 0))
            return total - avail, total
        except Exception:
            return 0, 0

    # -- Network -----------------------------------------------------------
    def _network(self):
        if psutil is None:
            return {"rx_rate": 0.0, "tx_rate": 0.0}
        io = psutil.net_io_counters()
        now = time.monotonic()
        with self._lock:
            last, last_time = self._last_net, self._last_net_time
            self._last_net, self._last_net_time = io, now
        if last is None or last_time is None or now <= last_time:
            return {"rx_rate": 0.0, "tx_rate": 0.0}
        dt = now - last_time
        return {
            "rx_rate": max(0.0, (io.bytes_recv - last.bytes_recv) / dt),
            "tx_rate": max(0.0, (io.bytes_sent - last.bytes_sent) / dt),
        }

    # -- Uptime / battery --------------------------------------------------
    def _uptime(self):
        if psutil is not None:
            return time.time() - psutil.boot_time()
        if IS_WINDOWS:
            return ctypes.windll.kernel32.GetTickCount64() / 1000.0
        try:
            with open("/proc/uptime") as f:
                return float(f.read().split()[0])
        except Exception:
            return 0.0

    def _battery(self):
        if psutil is None:
            return None
        try:
            b = psutil.sensors_battery()
        except Exception:
            return None
        if b is None:
            return None
        return {"percent": round(b.percent), "plugged": bool(b.power_plugged)}

    def _disks(self):
        roots = []
        if IS_WINDOWS:
            for letter in "CDEFGHIJKLMNOPQRSTUVWXYZ":
                root = f"{letter}:\\"
                if os.path.exists(root):
                    roots.append(root)
        else:
            roots.append("/")
        out = []
        for root in roots:
            try:
                u = shutil.disk_usage(root)
            except Exception:
                continue
            if u.total == 0:
                continue
            out.append({
                "mount": root,
                "used": u.used,
                "total": u.total,
            })
        return out

    def snapshot(self):
        cpu = round(self._cpu_percent(), 1)
        used, total = self._memory()
        net = self._network()
        return {
            "online": True,
            "host": socket.gethostname(),
            "os": platform.system(),
            "uptime": self._uptime(),
            "cpu": cpu,
            "cores": os.cpu_count() or 1,
            "memory_used": used,
            "memory_total": total,
            "memory_percent": round(used / total * 100, 1) if total else 0.0,
            "disks": self._disks(),
            "network": net,
            "battery": self._battery(),
            "time": time.time(),
        }


# --------------------------------------------------------------------------
# Downloads monitor
# --------------------------------------------------------------------------

class DownloadsMonitor:
    """Reports files that are still being written, plus qBittorrent torrents."""

    def __init__(self, config):
        self.config = config
        self._lock = threading.Lock()
        # path -> (last_size, last_mtime, last_seen, rate)
        self._seen = {}
        self._qb_auth = None
        self._qb_auth_time = 0.0

    def scan(self):
        now = time.time()
        dirs = self.config.get("download_dirs") or []
        active = []

        with self._lock:
            seen = self._seen

        for folder in dirs:
            if not os.path.isdir(folder):
                continue
            try:
                entries = list(os.scandir(folder))
            except Exception:
                continue
            for entry in entries:
                if not entry.is_file(follow_symlinks=False):
                    continue
                name = entry.name
                if name.endswith((".crdownload", ".part", ".tmp", ".download")):
                    # Still growing — include unconditionally.
                    pass
                try:
                    st = entry.stat()
                except Exception:
                    continue
                # Only care about files touched in the last few minutes.
                if now - st.st_mtime > 180:
                    continue
                prev = seen.get(entry.path)
                if prev is None:
                    rate = 0.0
                else:
                    dt = now - prev[2]
                    rate = max(0.0, (st.st_size - prev[0]) / dt) if dt > 0 else 0.0
                seen[entry.path] = (st.st_size, st.st_mtime, now, rate)
                if rate > 0 or name.endswith((".crdownload", ".part", ".tmp", ".download")):
                    active.append({
                        "id": entry.path,
                        "name": name,
                        "size": st.st_size,
                        "rate": rate,
                        "modified": st.st_mtime,
                        "source": "disk",
                    })

        # Drop stale entries.
        with self._lock:
            for path in list(self._seen.keys()):
                if now - self._seen[path][2] > 300:
                    del self._seen[path]

        active.sort(key=lambda d: d["rate"], reverse=True)
        return active

    def _qb_request(self, path, data=None, headers=None):
        qb = self.config.get("qbittorrent") or {}
        url = (qb.get("url") or "").rstrip("/") + path
        req = urllib.request.Request(url, data=data, headers=headers or {})
        with urllib.request.urlopen(req, timeout=4) as resp:
            return resp.read(), resp.headers

    def _qb_login(self):
        qb = self.config.get("qbittorrent") or {}
        if not qb.get("url"):
            return None
        now = time.time()
        if self._qb_auth and now - self._qb_auth_time < 600:
            return self._qb_auth
        body = urllib.parse.urlencode({
            "username": qb.get("username", ""),
            "password": qb.get("password", ""),
        }).encode()
        headers = {"Content-Type": "application/x-www-form-urlencoded",
                   "Referer": qb.get("url")}
        try:
            _, resp_headers = self._qb_request("/api/v2/auth/login", body, headers)
        except Exception:
            return None
        cookie = resp_headers.get("Set-Cookie", "")
        if not cookie:
            return None
        self._qb_auth = cookie.split(";")[0]
        self._qb_auth_time = now
        return self._qb_auth

    def torrents(self):
        qb = self.config.get("qbittorrent") or {}
        if not qb.get("url"):
            return []
        cookie = self._qb_login()
        if not cookie:
            return []
        try:
            raw, _ = self._qb_request(
                "/api/v2/torrents/info?filter=active",
                headers={"Cookie": cookie, "Referer": qb.get("url")})
            items = json.loads(raw.decode("utf-8") or "[]")
        except Exception:
            self._qb_auth = None
            return []

        out = []
        for t in items:
            size = t.get("size") or 0
            done = t.get("completed") or 0
            out.append({
                "id": t.get("hash", t.get("name", "")),
                "name": t.get("name", "Torrent"),
                "size": size,
                "done": done,
                "progress": t.get("progress", 0.0),
                "rate": t.get("dlspeed", 0),
                "eta": t.get("eta", 0),
                "state": t.get("state", ""),
                "source": "qbittorrent",
            })
        return out

    def snapshot(self):
        return {"items": self.scan() + self.torrents(), "time": time.time()}


# --------------------------------------------------------------------------
# Actions
# --------------------------------------------------------------------------

VK_MEDIA = {
    "play_pause": 0xB3,
    "next": 0xB0,
    "previous": 0xB1,
    "stop": 0xB2,
    "volume_up": 0xAF,
    "volume_down": 0xAE,
    "mute": 0xAD,
}
KEYEVENTF_KEYUP = 0x0002


def _press_vk(vk):
    user32 = ctypes.windll.user32
    user32.keybd_event(vk, 0, 0, 0)
    time.sleep(0.03)
    user32.keybd_event(vk, 0, KEYEVENTF_KEYUP, 0)


def run_action(config, name):
    if name in VK_MEDIA:
        if not IS_WINDOWS:
            raise RuntimeError("media keys are only implemented on Windows")
        _press_vk(VK_MEDIA[name])
        return f"sent {name}"

    if name == "lock":
        if IS_WINDOWS:
            ctypes.windll.user32.LockWorkStation()
        else:
            raise RuntimeError("lock is only implemented on Windows")
        return "locked"

    if name == "sleep":
        if IS_WINDOWS:
            ctypes.windll.powrprof.SetSuspendState(0, 1, 0)
        else:
            raise RuntimeError("sleep is only implemented on Windows")
        return "sleeping"

    if name == "shutdown":
        _system_power("/s")
        return "shutting down"

    if name == "restart":
        _system_power("/r")
        return "restarting"

    if name == "cancel_power":
        if IS_WINDOWS:
            subprocess.run(["shutdown", "/a"], check=False,
                           creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        return "cancelled"

    if name.startswith("launch:"):
        app = name.split(":", 1)[1]
        path = (config.get("apps") or {}).get(app)
        if not path:
            raise RuntimeError(f"app '{app}' is not in the whitelist")
        _launch(path)
        return f"launched {app}"

    if name.startswith("command:"):
        cmd = name.split(":", 1)[1]
        line = (config.get("commands") or {}).get(cmd)
        if not line:
            raise RuntimeError(f"command '{cmd}' is not in the whitelist")
        _launch(line, shell=True)
        return f"ran {cmd}"

    raise RuntimeError(f"unknown action '{name}'")


def _system_power(flag):
    if IS_WINDOWS:
        subprocess.run(["shutdown", flag, "/t", "0"], check=False,
                       creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    else:
        subprocess.run(["shutdown", "-h" if flag == "/s" else "-r", "now"], check=False)


def _launch(path, shell=False):
    kwargs = {"shell": shell}
    if IS_WINDOWS:
        kwargs["creationflags"] = getattr(subprocess, "DETACHED_PROCESS", 0) | \
            getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
    else:
        kwargs["start_new_session"] = True
    subprocess.Popen(path if shell else [path], **kwargs)


# --------------------------------------------------------------------------
# Processes
# --------------------------------------------------------------------------

def _tasklist_processes():
    """Fallback used on Windows when psutil is not installed (memory only)."""
    import csv
    out = []
    try:
        raw = subprocess.run(
            ["tasklist", "/fo", "csv", "/nh"],
            capture_output=True, text=True, timeout=8,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        ).stdout
    except Exception:
        return out
    for row in csv.reader(raw.splitlines()):
        if len(row) < 5:
            continue
        try:
            pid = int(row[1])
            mem_kb = int(row[4].split()[0].replace(",", "").replace(".", ""))
        except Exception:
            continue
        out.append({"pid": pid, "name": row[0], "memory": mem_kb * 1024, "cpu": 0.0})
    return out


def _posix_processes():
    out = []
    try:
        raw = subprocess.run(
            ["ps", "-eo", "pid,pcpu,rss,comm"],
            capture_output=True, text=True, timeout=5,
        ).stdout
    except Exception:
        return out
    for line in raw.splitlines()[1:]:
        parts = line.split(None, 3)
        if len(parts) < 4:
            continue
        try:
            out.append({
                "pid": int(parts[0]),
                "name": parts[3].strip(),
                "memory": float(parts[2]) * 1024,
                "cpu": float(parts[1]),
            })
        except Exception:
            continue
    return out


def top_processes(limit=15):
    """Top processes by memory and by CPU, merged into one list."""
    items = []
    if psutil is not None:
        for proc in psutil.process_iter(["pid", "name", "cpu_percent", "memory_info"]):
            try:
                info = proc.info
                mem = info.get("memory_info")
                items.append({
                    "pid": info["pid"],
                    "name": info.get("name") or "?",
                    "memory": mem.rss if mem is not None else 0,
                    "cpu": round(info.get("cpu_percent") or 0.0, 1),
                })
            except (psutil.NoSuchProcess, psutil.AccessDenied, psutil.ZombieProcess):
                continue
    elif IS_WINDOWS:
        items = _tasklist_processes()
    else:
        items = _posix_processes()

    by_memory = sorted(items, key=lambda p: p["memory"], reverse=True)[:limit]
    by_cpu = sorted(items, key=lambda p: p["cpu"], reverse=True)[:limit]

    merged = {}
    for proc in by_memory + by_cpu:
        merged[proc["pid"]] = proc
    return sorted(merged.values(), key=lambda p: p["memory"], reverse=True)


def end_process(pid, expected_name=None):
    """Ends one process by PID. If a name was given it must still match."""
    try:
        pid = int(pid)
    except (TypeError, ValueError):
        raise RuntimeError("invalid pid")
    if pid <= 0 or pid == os.getpid():
        raise RuntimeError("that process cannot be ended")

    if psutil is not None:
        try:
            proc = psutil.Process(pid)
            name = proc.name()
            if expected_name and name != expected_name:
                raise RuntimeError("the process changed since it was listed - refresh and try again")
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except psutil.TimeoutExpired:
                proc.kill()
            return f"ended {name} ({pid})"
        except psutil.NoSuchProcess:
            raise RuntimeError("that process is no longer running")
        except psutil.AccessDenied:
            raise RuntimeError("not allowed to end that process (try running the agent as administrator)")

    if IS_WINDOWS:
        result = subprocess.run(
            ["taskkill", "/PID", str(pid), "/F"],
            capture_output=True, text=True, timeout=10,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        if result.returncode != 0:
            raise RuntimeError("could not end that process (try running the agent as administrator)")
        return f"ended process {pid}"

    try:
        os.kill(pid, 15)
    except Exception as e:
        raise RuntimeError(str(e))
    return f"ended process {pid}"


# --------------------------------------------------------------------------
# Screenshot
# --------------------------------------------------------------------------

def capture_screenshot():
    """Captures the primary display and returns (image_bytes, content_type)."""
    if IS_WINDOWS:
        script = (
            "Add-Type -AssemblyName System.Windows.Forms,System.Drawing;"
            "$b=[System.Windows.Forms.Screen]::PrimaryScreen.Bounds;"
            "$bmp=New-Object System.Drawing.Bitmap $b.Width,$b.Height;"
            "$g=[System.Drawing.Graphics]::FromImage($bmp);"
            "$g.CopyFromScreen($b.Location,[System.Drawing.Point]::Empty,$b.Size);"
            "$ms=New-Object System.IO.MemoryStream;"
            "$bmp.Save($ms,[System.Drawing.Imaging.ImageFormat]::Jpeg);"
            "[Convert]::ToBase64String($ms.ToArray())"
        )
        result = subprocess.run(
            ["powershell", "-NoProfile", "-NonInteractive", "-Command", script],
            capture_output=True, text=True, timeout=30,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        raw = "".join(result.stdout.split())
        if result.returncode != 0 or not raw:
            raise RuntimeError("screenshot failed")
        return base64.b64decode(raw), "image/jpeg"

    if sys.platform == "darwin":
        tmp = os.path.join(tempfile.gettempdir(), "pc_commander_shot.jpg")
        subprocess.run(["screencapture", "-x", "-t", "jpg", tmp], check=True, timeout=20)
        with open(tmp, "rb") as f:
            data = f.read()
        try:
            os.remove(tmp)
        except OSError:
            pass
        return data, "image/jpeg"

    tmp = os.path.join(tempfile.gettempdir(), "pc_commander_shot.jpg")
    for cmd in (["import", "-window", "root", tmp], ["scrot", "-o", tmp]):
        try:
            subprocess.run(cmd, check=True, timeout=20)
            with open(tmp, "rb") as f:
                data = f.read()
            try:
                os.remove(tmp)
            except OSError:
                pass
            return data, "image/jpeg"
        except Exception:
            continue
    raise RuntimeError("no screenshot tool available on this system")


# --------------------------------------------------------------------------
# Mouse
# --------------------------------------------------------------------------

MOUSEEVENTF_MOVE = 0x0001
MOUSEEVENTF_LEFTDOWN = 0x0002
MOUSEEVENTF_LEFTUP = 0x0004
MOUSEEVENTF_RIGHTDOWN = 0x0008
MOUSEEVENTF_RIGHTUP = 0x0010
MOUSEEVENTF_WHEEL = 0x0800
WHEEL_DELTA = 120

_mouse_lock = threading.Lock()


def _mouse_event(flags, dx=0, dy=0, data=0):
    ctypes.windll.user32.mouse_event(flags, dx, dy, data, 0)


def mouse_move(dx, dy):
    """Moves the cursor by a relative amount in pixels."""
    if not IS_WINDOWS:
        raise RuntimeError("mouse control is only implemented on Windows")
    dx = int(round(float(dx)))
    dy = int(round(float(dy)))
    if dx == 0 and dy == 0:
        return "no movement"
    with _mouse_lock:
        _mouse_event(MOUSEEVENTF_MOVE, dx, dy)
    return f"moved {dx},{dy}"


def mouse_click(button="left"):
    if not IS_WINDOWS:
        raise RuntimeError("mouse control is only implemented on Windows")
    if button == "right":
        down, up = MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP
    elif button in ("left", None, ""):
        down, up = MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP
    else:
        raise RuntimeError(f"unsupported button '{button}'")
    with _mouse_lock:
        _mouse_event(down)
        time.sleep(0.02)
        _mouse_event(up)
    return f"{button} click"


def mouse_scroll(amount):
    """Scrolls by wheel notches: positive scrolls up (away from the user)."""
    if not IS_WINDOWS:
        raise RuntimeError("mouse control is only implemented on Windows")
    notches = int(round(float(amount)))
    if notches == 0:
        return "no scroll"
    step = WHEEL_DELTA if notches > 0 else -WHEEL_DELTA
    with _mouse_lock:
        for _ in range(abs(notches)):
            _mouse_event(MOUSEEVENTF_WHEEL, 0, 0, step)
            time.sleep(0.01)
    return f"scrolled {notches}"


def run_mouse_command(data):
    command = data.get("command", "")
    if command == "move":
        return mouse_move(data.get("dx", 0), data.get("dy", 0))
    if command == "click":
        return mouse_click(data.get("button", "left"))
    if command == "scroll":
        return mouse_scroll(data.get("dy", 0))
    raise RuntimeError(f"unknown mouse command '{command}'")


# --------------------------------------------------------------------------
# Keyboard
# --------------------------------------------------------------------------

KEYEVENTF_UNICODE = 0x0004
INPUT_KEYBOARD = 1

VK_SPECIAL = {
    "enter": 0x0D, "return": 0x0D,
    "esc": 0x1B, "escape": 0x1B,
    "tab": 0x09,
    "backspace": 0x08,
    "delete": 0x2E, "del": 0x2E,
    "up": 0x26, "down": 0x28, "left": 0x25, "right": 0x27,
    "home": 0x24, "end": 0x23, "space": 0x20,
}
VK_MODIFIERS = {
    "ctrl": 0x11, "control": 0x11,
    "alt": 0x12,
    "shift": 0x10,
    "win": 0x5B,
}


class _KEYBDINPUT(ctypes.Structure):
    _fields_ = [
        ("wVk", ctypes.c_ushort),
        ("wScan", ctypes.c_ushort),
        ("dwFlags", ctypes.c_uint32),
        ("time", ctypes.c_uint32),
        ("dwExtraInfo", ctypes.c_void_p),
    ]


class _MOUSEINPUT(ctypes.Structure):
    _fields_ = [
        ("dx", ctypes.c_long),
        ("dy", ctypes.c_long),
        ("mouseData", ctypes.c_uint32),
        ("dwFlags", ctypes.c_uint32),
        ("time", ctypes.c_uint32),
        ("dwExtraInfo", ctypes.c_void_p),
    ]


class _INPUT_UNION(ctypes.Union):
    _fields_ = [("ki", _KEYBDINPUT), ("mi", _MOUSEINPUT)]


class _INPUT(ctypes.Structure):
    _fields_ = [("type", ctypes.c_uint32), ("u", _INPUT_UNION)]


_keyboard_lock = threading.Lock()


def _key_input(vk=0, scan=0, flags=0):
    inp = _INPUT()
    inp.type = INPUT_KEYBOARD
    inp.u.ki.wVk = vk
    inp.u.ki.wScan = scan
    inp.u.ki.dwFlags = flags
    return inp


def _send_inputs(inputs):
    if not inputs:
        return
    arr = (_INPUT * len(inputs))(*inputs)
    ctypes.windll.user32.SendInput(len(inputs), arr, ctypes.sizeof(_INPUT))


def type_text(text):
    """Types text into the focused window using Unicode key events."""
    if not IS_WINDOWS:
        raise RuntimeError("keyboard control is only implemented on Windows")
    if not isinstance(text, str) or text == "":
        return "nothing to type"
    if len(text) > 2000:
        raise RuntimeError("text is too long (max 2000 characters)")

    raw = text.encode("utf-16-le")
    units = [raw[i] | (raw[i + 1] << 8) for i in range(0, len(raw), 2)]

    inputs = []
    for unit in units:
        if unit == 0x0A:  # newline -> Enter
            inputs.append(_key_input(vk=0x0D))
            inputs.append(_key_input(vk=0x0D, flags=KEYEVENTF_KEYUP))
        elif unit == 0x09:  # tab
            inputs.append(_key_input(vk=0x09))
            inputs.append(_key_input(vk=0x09, flags=KEYEVENTF_KEYUP))
        elif unit == 0x0D:  # ignore carriage return
            continue
        else:
            inputs.append(_key_input(scan=unit, flags=KEYEVENTF_UNICODE))
            inputs.append(_key_input(scan=unit, flags=KEYEVENTF_UNICODE | KEYEVENTF_KEYUP))

    with _keyboard_lock:
        for i in range(0, len(inputs), 64):
            _send_inputs(inputs[i:i + 64])
            time.sleep(0.005)
    return f"typed {len(text)} characters"


def _vk_for(key):
    k = (key or "").strip().lower()
    if k in VK_SPECIAL:
        return VK_SPECIAL[k]
    if len(k) == 1 and k.isalnum():
        return ord(k.upper())
    raise RuntimeError(f"unknown key '{key}'")


def press_key(key, modifiers=None):
    """Presses one key, optionally holding modifiers such as ctrl/alt/shift."""
    if not IS_WINDOWS:
        raise RuntimeError("keyboard control is only implemented on Windows")
    vk = _vk_for(key)

    mods = []
    for name in modifiers or []:
        name = str(name).lower()
        if name not in VK_MODIFIERS:
            raise RuntimeError(f"unknown modifier '{name}'")
        mods.append(VK_MODIFIERS[name])

    with _keyboard_lock:
        for m in mods:
            ctypes.windll.user32.keybd_event(m, 0, 0, 0)
            time.sleep(0.01)
        ctypes.windll.user32.keybd_event(vk, 0, 0, 0)
        time.sleep(0.02)
        ctypes.windll.user32.keybd_event(vk, 0, KEYEVENTF_KEYUP, 0)
        for m in reversed(mods):
            time.sleep(0.01)
            ctypes.windll.user32.keybd_event(m, 0, KEYEVENTF_KEYUP, 0)

    label = "+".join(list(modifiers or []) + [key])
    return f"pressed {label}"


def run_keyboard_command(data):
    command = data.get("command", "")
    if command == "text":
        return type_text(data.get("text", ""))
    if command == "key":
        return press_key(data.get("key", ""), data.get("modifiers"))
    raise RuntimeError(f"unknown keyboard command '{command}'")


# --------------------------------------------------------------------------
# Files
# --------------------------------------------------------------------------

def _file_roots():
    roots = []
    for root in (CFG.get("file_roots") or [os.path.expanduser("~")]):
        try:
            roots.append(os.path.realpath(os.path.expandvars(os.path.expanduser(str(root)))))
        except Exception:
            continue
    return roots


def _allowed_real_path(path):
    """Returns the real path if it sits inside a configured file root."""
    if not path:
        roots = _file_roots()
        if not roots:
            raise RuntimeError("no file roots are configured")
        return roots[0]
    real = os.path.realpath(path)
    real_key = os.path.normcase(real)
    for root in _file_roots():
        root_key = os.path.normcase(root).rstrip(os.sep)
        if real_key == root_key or real_key.startswith(root_key + os.sep):
            return real
    raise PermissionError("that path is outside the configured file roots")


def _within_any_root(path):
    try:
        _allowed_real_path(path)
        return True
    except Exception:
        return False


def list_directory(path):
    real = _allowed_real_path(path)
    if not os.path.isdir(real):
        raise RuntimeError("not a folder")
    entries = []
    try:
        with os.scandir(real) as iterator:
            for entry in iterator:
                try:
                    st = entry.stat()
                    is_dir = entry.is_dir()
                except Exception:
                    continue
                entries.append({
                    "name": entry.name,
                    "path": os.path.join(real, entry.name),
                    "is_dir": is_dir,
                    "size": 0 if is_dir else st.st_size,
                    "modified": st.st_mtime,
                })
    except PermissionError:
        raise RuntimeError("not allowed to read that folder")
    entries.sort(key=lambda e: (not e["is_dir"], e["name"].lower()))
    parent = os.path.dirname(real)
    if parent == real or not _within_any_root(parent):
        parent = None
    return {"path": real, "parent": parent, "roots": _file_roots(), "entries": entries}


def read_file_for_download(path):
    real = _allowed_real_path(path)
    if not os.path.isfile(real):
        raise RuntimeError("not a file")
    with open(real, "rb") as f:
        return f.read(), os.path.basename(real)


# --------------------------------------------------------------------------
# Sleep timer
# --------------------------------------------------------------------------

class SleepTimer:
    """Schedules one sleep or shutdown after a delay and reports what is left."""

    def __init__(self):
        self._lock = threading.Lock()
        self._action = None
        self._ends_at = None
        self._total = 0.0
        self._cancel = None

    def schedule(self, action, delay_seconds):
        action = (action or "").strip().lower()
        if action not in ("sleep", "shutdown"):
            raise RuntimeError("action must be 'sleep' or 'shutdown'")
        try:
            delay = float(delay_seconds)
        except (TypeError, ValueError):
            raise RuntimeError("invalid delay")
        if not (1 <= delay <= 86_400):
            raise RuntimeError("delay must be between 1 second and 24 hours")

        self.cancel()
        event = threading.Event()
        with self._lock:
            self._action = action
            self._ends_at = time.time() + delay
            self._total = delay
            self._cancel = event
        threading.Thread(
            target=self._run, args=(action, delay, event), daemon=True
        ).start()
        return self.status()

    def _run(self, action, delay, event):
        if event.wait(timeout=delay):
            return
        with self._lock:
            if self._cancel is not event:
                return
            self._action = None
            self._ends_at = None
            self._total = 0.0
            self._cancel = None
        try:
            run_action(CFG, action)
        except Exception as e:
            print(f"[timer] could not {action}: {e}")

    def cancel(self):
        with self._lock:
            event = self._cancel
            self._action = None
            self._ends_at = None
            self._total = 0.0
            self._cancel = None
        if event is not None:
            event.set()
        return self.status()

    def status(self):
        with self._lock:
            if self._action is None or self._ends_at is None:
                return {
                    "active": False,
                    "action": None,
                    "remaining": 0.0,
                    "total": 0.0,
                    "ends_at": None,
                }
            remaining = max(0.0, self._ends_at - time.time())
            return {
                "active": True,
                "action": self._action,
                "remaining": round(remaining, 1),
                "total": round(self._total, 1),
                "ends_at": self._ends_at,
            }


def _describe_delay(seconds):
    seconds = int(round(float(seconds)))
    if seconds >= 3600 and seconds % 3600 == 0:
        return f"{seconds // 3600} h"
    if seconds >= 60 and seconds % 60 == 0:
        return f"{seconds // 60} min"
    return f"{seconds} s"


# --------------------------------------------------------------------------
# Shortcuts (launch apps & whitelisted commands)
# --------------------------------------------------------------------------

_config_lock = threading.Lock()


def _shortcut_key(kind):
    kind = (kind or "").strip().lower()
    if kind not in ("app", "command"):
        raise RuntimeError("kind must be 'app' or 'command'")
    return "apps" if kind == "app" else "commands"


def _clean_shortcut_name(name):
    name = (name or "").strip()
    if not name:
        raise RuntimeError("a name is required")
    if len(name) > 64:
        raise RuntimeError("the name is too long (max 64 characters)")
    if ":" in name or any(ch in name for ch in "\r\n\t"):
        raise RuntimeError("the name can't contain ':' or line breaks")
    return name


def _save_config():
    with open(CONFIG_PATH, "w", encoding="utf-8") as f:
        json.dump(CFG, f, indent=2)


def shortcuts_snapshot():
    with _config_lock:
        apps = [{"name": n, "target": p} for n, p in sorted((CFG.get("apps") or {}).items())]
        commands = [{"name": n, "target": c} for n, c in sorted((CFG.get("commands") or {}).items())]
    return {"apps": apps, "commands": commands}


def update_shortcut(data):
    key = _shortcut_key(data.get("kind"))
    op = (data.get("op") or "").strip().lower()
    with _config_lock:
        items = CFG.setdefault(key, {})
        if op == "add":
            name = _clean_shortcut_name(data.get("name"))
            target = (data.get("target") or "").strip()
            if not target:
                raise RuntimeError("a target is required")
            if name in items:
                raise RuntimeError(f"'{name}' already exists")
            items[name] = target
            _save_config()
            message = f"added {name}"
        elif op == "rename":
            old_name = _clean_shortcut_name(data.get("old_name"))
            new_name = _clean_shortcut_name(data.get("new_name"))
            if old_name not in items:
                raise RuntimeError(f"'{old_name}' was not found")
            if new_name != old_name and new_name in items:
                raise RuntimeError(f"'{new_name}' already exists")
            CFG[key] = {
                (new_name if k == old_name else k): v for k, v in items.items()
            }
            _save_config()
            message = f"renamed {old_name} to {new_name}"
        elif op == "remove":
            name = _clean_shortcut_name(data.get("name"))
            if name not in items:
                raise RuntimeError(f"'{name}' was not found")
            del items[name]
            _save_config()
            message = f"removed {name}"
        else:
            raise RuntimeError(f"unknown shortcut operation '{op}'")
    return message


# --------------------------------------------------------------------------
# HTTP server
# --------------------------------------------------------------------------

CFG = load_config()
STATS = StatsCollector()
DOWNLOADS = DownloadsMonitor(CFG)
TIMER = SleepTimer()


def _json_bytes(payload):
    return json.dumps(payload).encode("utf-8")


class Handler(BaseHTTPRequestHandler):
    server_version = "PCCommander/1.0"

    def log_message(self, *args):
        pass

    def _send(self, code, payload):
        body = _json_bytes(payload)
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _send_bytes(self, code, body, content_type):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _send_file(self, code, body, name):
        self.send_response(code)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header(
            "Content-Disposition",
            "attachment; filename*=UTF-8''" + urllib.parse.quote(name),
        )
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _handle_files(self):
        parsed = urllib.parse.urlparse(self.path)
        query = urllib.parse.parse_qs(parsed.query)
        requested = query.get("path", [""])[0]
        try:
            if parsed.path == "/api/files":
                self._send(200, list_directory(requested))
            elif parsed.path == "/api/files/download":
                body, name = read_file_for_download(requested)
                self._send_file(200, body, name)
            else:
                self._send(404, {"error": "not found"})
        except PermissionError as e:
            self._send(403, {"error": str(e)})
        except Exception as e:
            self._send(400, {"error": str(e)})

    def _authorized(self):
        token = self.headers.get("X-PC-Token", "")
        return bool(token) and hmac.compare_digest(token, CFG.get("token", ""))

    def do_GET(self):
        if self.path == "/api/ping":
            self._send(200, {"ok": True, "host": socket.gethostname()})
            return
        if not self._authorized():
            self._send(401, {"error": "unauthorized"})
            return
        if self.path == "/api/status":
            self._send(200, STATS.snapshot())
        elif self.path.startswith("/api/files"):
            self._handle_files()
        elif self.path == "/api/downloads":
            self._send(200, DOWNLOADS.snapshot())
        elif self.path == "/api/processes":
            self._send(200, {"processes": top_processes(), "time": time.time()})
        elif self.path == "/api/screenshot":
            try:
                body, content_type = capture_screenshot()
                self._send_bytes(200, body, content_type)
            except Exception as e:
                self._send(500, {"error": str(e)})
        elif self.path == "/api/timer":
            self._send(200, TIMER.status())
        elif self.path == "/api/shortcuts":
            self._send(200, shortcuts_snapshot())
        elif self.path == "/api/config":
            # Only what the phone needs to render the UI.
            self._send(200, {
                "apps": sorted((CFG.get("apps") or {}).keys()),
                "commands": sorted((CFG.get("commands") or {}).keys()),
                "host": socket.gethostname(),
                "mac_address": CFG.get("mac_address") or "",
            })
        else:
            self._send(404, {"error": "not found"})

    def do_POST(self):
        if not self._authorized():
            self._send(401, {"error": "unauthorized"})
            return
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b"{}"
        try:
            data = json.loads(raw.decode("utf-8") or "{}")
            if self.path == "/api/action":
                message = run_action(CFG, data.get("action", ""))
                self._send(200, {"ok": True, "message": message})
            elif self.path == "/api/processes/kill":
                message = end_process(data.get("pid"), data.get("name"))
                self._send(200, {"ok": True, "message": message})
            elif self.path == "/api/mouse":
                message = run_mouse_command(data)
                self._send(200, {"ok": True, "message": message})
            elif self.path == "/api/keyboard":
                message = run_keyboard_command(data)
                self._send(200, {"ok": True, "message": message})
            elif self.path == "/api/timer":
                delay = data.get("delay_seconds", 0)
                status = TIMER.schedule(data.get("action", ""), delay)
                self._send(200, {
                    "ok": True,
                    "message": f"{status['action']} in {_describe_delay(delay)}",
                    "timer": status,
                })
            elif self.path == "/api/timer/cancel":
                status = TIMER.cancel()
                self._send(200, {"ok": True, "message": "timer cancelled", "timer": status})
            elif self.path == "/api/shortcuts":
                message = update_shortcut(data)
                payload = {"ok": True, "message": message}
                payload.update(shortcuts_snapshot())
                self._send(200, payload)
            else:
                self._send(404, {"error": "not found"})
        except Exception as e:
            self._send(400, {"ok": False, "error": str(e)})


def _candidate_addresses():
    addrs = []
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if ip not in addrs and not ip.startswith("127."):
                addrs.append(ip)
    except Exception:
        pass
    return addrs


def main():
    port = int(CFG.get("port", 8765))
    server = ThreadingHTTPServer(("0.0.0.0", port), Handler)
    host = socket.gethostname()
    token = CFG.get("token", "")
    print("=" * 60)
    print(f" PC Commander agent — {host}")
    print("=" * 60)
    addrs = _candidate_addresses()
    for ip in addrs:
        print(f"  http://{ip}:{port}")
    if not addrs:
        print(f"  http://<this-pc-ip>:{port}")
    print(f"  Token: {token}")
    print()
    print(" Enter the address above and this token in the iPhone app.")
    print(" With Tailscale installed, the 100.x.x.x address also works.")
    print(" Press Ctrl+C to stop.")
    print("=" * 60)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")


if __name__ == "__main__":
    main()
