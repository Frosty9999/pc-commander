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
import re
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
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

try:
    import psutil  # type: ignore
except Exception:
    psutil = None

try:
    import winreg  # type: ignore
except Exception:
    winreg = None

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
CONFIG_PATH = os.path.join(BASE_DIR, "config.json")

if sys.stdout is None or sys.stderr is None:
    # Launched with pythonw (no console window): keep the output in agent.log
    # so the tray's "Open logs" still shows the addresses and pairing token.
    _log_stream = open(os.path.join(BASE_DIR, "agent.log"), "a", encoding="utf-8", buffering=1)
    if sys.stdout is None:
        sys.stdout = _log_stream
    if sys.stderr is None:
        sys.stderr = _log_stream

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

# Reported to the app so Settings can show what this agent supports and older
# app/agent pairs can explain when a feature needs an updated agent.
AGENT_VERSION = "1.3"
AGENT_FEATURES = [
    "Live stats",
    "Downloads",
    "Processes",
    "Screenshots and live screen",
    "Screen pointer control",
    "Touchpad and keyboard",
    "Files browser",
    "File search",
    "Content search",
    "File preview",
    "Text file editing",
    "File management",
    "File upload",
    "Folder zip download",
    "Disk usage",
    "Sleep timer",
    "Keep awake",
    "Clipboard",
    "Clipboard history",
    "Volume and audio output",
    "Brightness",
    "Startup apps",
    "Recycle Bin",
    "Launch buttons",
    "Torrent controls",
    "Activity log",
    "Wake-on-LAN info",
    "Agent self-update",
]

# Where the app's Update agent button gets a newer agent from.
AGENT_UPDATE_URL = (
    "https://raw.githubusercontent.com/Frosty9999/pc-commander/main/server/pc_commander_server.py"
)
AGENT_SCRIPT_PATH = os.path.abspath(__file__)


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
            "gpu": GPU.snapshot(),
            "cursor": cursor_position(),
            "now_playing": MEDIA.now_playing(),
            "time": time.time(),
        }


# --------------------------------------------------------------------------
# GPU (NVIDIA via nvidia-smi)
# --------------------------------------------------------------------------

class GpuMonitor:
    """Reads NVIDIA GPU load and VRAM through nvidia-smi when it is available."""

    def __init__(self):
        self._lock = threading.Lock()
        self._cached = None
        self._checked_at = 0.0
        self._available = None  # None = not checked yet, False = no nvidia-smi

    def snapshot(self):
        with self._lock:
            now = time.monotonic()
            if now - self._checked_at < 2.0:
                return self._cached
            self._checked_at = now
            if self._available is False:
                return None
            try:
                result = subprocess.run(
                    ["nvidia-smi",
                     "--query-gpu=name,utilization.gpu,memory.used,memory.total",
                     "--format=csv,noheader,nounits"],
                    capture_output=True, text=True, timeout=3,
                    creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
                )
            except FileNotFoundError:
                self._available = False
                self._cached = None
                return None
            except Exception:
                return self._cached
            if result.returncode != 0:
                self._available = True
                self._cached = None
                return None
            lines = [ln for ln in result.stdout.strip().splitlines() if ln.strip()]
            if not lines:
                self._available = True
                self._cached = None
                return None
            parts = [p.strip() for p in lines[0].split(",")]
            if len(parts) < 4:
                self._cached = None
                return None
            try:
                name = parts[0]
                percent = float(parts[1].replace("[N/A]", "0"))
                used = float(parts[2].replace("[N/A]", "0")) * 1024 * 1024
                total = float(parts[3].replace("[N/A]", "0")) * 1024 * 1024
            except ValueError:
                self._cached = None
                return None
            self._available = True
            self._cached = {
                "name": name,
                "percent": round(percent, 1),
                "memory_used": used,
                "memory_total": total,
            }
            return self._cached


# --------------------------------------------------------------------------
# Downloads monitor
# --------------------------------------------------------------------------

class DownloadsMonitor:
    """Reports files that are still being written, qBittorrent torrents, and
    recently finished downloads from the watched folders."""

    TEMP_SUFFIXES = (".crdownload", ".part", ".tmp", ".download")
    RECENT_WINDOW = 24 * 3600
    RECENT_LIMIT = 20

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
                is_temp = name.endswith(self.TEMP_SUFFIXES)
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
                if rate > 0 or is_temp:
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

    def recent(self, skip):
        """Files finished in the watched folders in the last day, newest first."""
        now = time.time()
        items = []
        for folder in self.config.get("download_dirs") or []:
            if not os.path.isdir(folder):
                continue
            try:
                entries = list(os.scandir(folder))
            except Exception:
                continue
            for entry in entries:
                if entry.path in skip or not entry.is_file(follow_symlinks=False):
                    continue
                if entry.name.endswith(self.TEMP_SUFFIXES):
                    continue
                try:
                    st = entry.stat()
                except Exception:
                    continue
                if now - st.st_mtime > self.RECENT_WINDOW:
                    continue
                items.append({
                    "id": entry.path,
                    "name": entry.name,
                    "size": st.st_size,
                    "rate": 0,
                    "modified": st.st_mtime,
                    "source": "recent",
                })
        items.sort(key=lambda d: d["modified"], reverse=True)
        return items[:self.RECENT_LIMIT]

    def today_summary(self, skip):
        """Bytes and count of files finished in the watched folders since local midnight."""
        lt = time.localtime()
        midnight = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, 0, 0, 0, 0, 0, -1))
        total = 0
        files = 0
        for folder in self.config.get("download_dirs") or []:
            if not os.path.isdir(folder):
                continue
            try:
                entries = list(os.scandir(folder))
            except Exception:
                continue
            for entry in entries:
                if entry.path in skip or not entry.is_file(follow_symlinks=False):
                    continue
                if entry.name.endswith(self.TEMP_SUFFIXES):
                    continue
                try:
                    st = entry.stat()
                except Exception:
                    continue
                if st.st_mtime < midnight:
                    continue
                total += st.st_size
                files += 1
        return total, files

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
                "/api/v2/torrents/info",
                headers={"Cookie": cookie, "Referer": qb.get("url")})
            items = json.loads(raw.decode("utf-8") or "[]")
        except Exception:
            self._qb_auth = None
            return []

        out = []
        for t in items:
            state = str(t.get("state", ""))
            paused = "paused" in state.lower() or "stopped" in state.lower()
            progress = t.get("progress", 0.0)
            active = (t.get("dlspeed", 0) or 0) > 0 or (t.get("upspeed", 0) or 0) > 0
            # Active transfers, paused ones (so they can be resumed), and any
            # unfinished download, without listing completed seeding torrents.
            if not (active or paused or (progress and progress < 1)):
                continue
            size = t.get("size") or 0
            done = t.get("completed") or 0
            out.append({
                "id": t.get("hash", t.get("name", "")),
                "name": t.get("name", "Torrent"),
                "size": size,
                "done": done,
                "progress": progress,
                "rate": t.get("dlspeed", 0),
                "eta": t.get("eta", 0),
                "state": state,
                "paused": paused,
                "source": "qbittorrent",
            })
        return out

    def control_torrent(self, torrent_hash, action):
        """Pauses or resumes one torrent through the qBittorrent WebUI API."""
        qb = self.config.get("qbittorrent") or {}
        if not qb.get("url"):
            raise RuntimeError("qBittorrent is not configured in the agent config")
        action = (action or "").strip().lower()
        if action not in ("pause", "resume"):
            raise RuntimeError("action must be 'pause' or 'resume'")
        torrent_hash = (torrent_hash or "").strip()
        if not torrent_hash:
            raise RuntimeError("a torrent hash is required")
        cookie = self._qb_login()
        if not cookie:
            raise RuntimeError("could not sign in to qBittorrent")
        body = urllib.parse.urlencode({"hashes": torrent_hash}).encode()
        headers = {
            "Cookie": cookie,
            "Referer": qb.get("url"),
            "Content-Type": "application/x-www-form-urlencoded",
        }
        # qBittorrent 5 renamed pause/resume to stop/start, so try both.
        if action == "pause":
            paths = ("/api/v2/torrents/pause", "/api/v2/torrents/stop")
        else:
            paths = ("/api/v2/torrents/resume", "/api/v2/torrents/start")
        last_error = None
        for path in paths:
            try:
                self._qb_request(path, body, headers)
                return ("paused " if action == "pause" else "resumed ") + torrent_hash[:8]
            except Exception as e:
                last_error = e
                if getattr(e, "code", None) == 404:
                    continue
                break
        self._qb_auth = None
        raise RuntimeError(f"qBittorrent did not accept the {action} request: {last_error}")

    def snapshot(self):
        active = self.scan()
        skip = {d["id"] for d in active}
        today_bytes, today_files = self.today_summary(skip)
        return {
            "items": active + self.torrents(),
            "recent": self.recent(skip),
            "today_bytes": today_bytes,
            "today_files": today_files,
            "time": time.time(),
        }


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
# Displays
# --------------------------------------------------------------------------

class _RECT(ctypes.Structure):
    _fields_ = [
        ("left", ctypes.c_long),
        ("top", ctypes.c_long),
        ("right", ctypes.c_long),
        ("bottom", ctypes.c_long),
    ]


class _MONITORINFO(ctypes.Structure):
    _fields_ = [
        ("cbSize", ctypes.c_uint32),
        ("rcMonitor", _RECT),
        ("rcWork", _RECT),
        ("dwFlags", ctypes.c_uint32),
    ]


def list_displays():
    """The PC's displays with their virtual-desktop rectangles, primary first."""
    if not IS_WINDOWS:
        w, h = screen_size()
        if w <= 0 or h <= 0:
            return []
        return [{"index": 0, "name": "Display 1", "x": 0, "y": 0,
                 "width": w, "height": h, "primary": True}]
    user32 = ctypes.windll.user32
    try:
        user32.GetMonitorInfoW.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        user32.GetMonitorInfoW.restype = ctypes.c_int
    except Exception:
        pass
    found = []

    def _callback(hmonitor, hdc, lprect, data):
        info = _MONITORINFO()
        info.cbSize = ctypes.sizeof(_MONITORINFO)
        try:
            ok = user32.GetMonitorInfoW(hmonitor, ctypes.byref(info))
        except Exception:
            ok = 0
        if ok:
            r = info.rcMonitor
            found.append({
                "x": int(r.left),
                "y": int(r.top),
                "width": int(r.right - r.left),
                "height": int(r.bottom - r.top),
                "primary": bool(info.dwFlags & 1),
            })
        return 1

    try:
        callback_type = ctypes.WINFUNCTYPE(
            ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p,
            ctypes.c_void_p, ctypes.c_void_p,
        )(_callback)
        user32.EnumDisplayMonitors(None, None, callback_type, 0)
    except Exception:
        pass
    found.sort(key=lambda d: (not d["primary"], d["x"], d["y"]))
    displays = []
    for i, d in enumerate(found):
        d["index"] = i
        d["name"] = f"Display {i + 1}" + (" (Primary)" if d["primary"] else "")
        displays.append({
            "index": d["index"],
            "name": d["name"],
            "x": d["x"],
            "y": d["y"],
            "width": d["width"],
            "height": d["height"],
            "primary": d["primary"],
        })
    return displays


def _virtual_desktop(displays):
    left = min(d["x"] for d in displays)
    top = min(d["y"] for d in displays)
    right = max(d["x"] + d["width"] for d in displays)
    bottom = max(d["y"] + d["height"] for d in displays)
    return left, top, right - left, bottom - top


# --------------------------------------------------------------------------
# Screenshot
# --------------------------------------------------------------------------

def capture_screenshot(display_index=0):
    """Captures one display (0-based index) and returns (image_bytes, content_type)."""
    if IS_WINDOWS:
        displays = list_displays()
        chosen = None
        try:
            wanted = int(display_index)
        except (TypeError, ValueError):
            wanted = 0
        for d in displays:
            if d["index"] == wanted:
                chosen = d
                break
        if chosen is None and displays:
            chosen = displays[0]
        if chosen is not None:
            x, y = chosen["x"], chosen["y"]
            w, h = chosen["width"], chosen["height"]
        else:
            x = y = 0
            w, h = screen_size()
        if w <= 0 or h <= 0:
            raise RuntimeError("could not read the display size")
        try:
            return CAPTURE.capture(x, y, w, h), "image/jpeg"
        except Exception as e:
            print(f"[capture] persistent helper unavailable ({e}); using a one-shot capture")
            return _capture_screenshot_oneshot(x, y, w, h), "image/jpeg"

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
MOUSEEVENTF_ABSOLUTE = 0x8000
MOUSEEVENTF_VIRTUALDESK = 0x4000
WHEEL_DELTA = 120

_mouse_lock = threading.Lock()


def screen_size():
    """Primary display size in pixels (0, 0 when unknown)."""
    if IS_WINDOWS:
        user32 = ctypes.windll.user32
        return user32.GetSystemMetrics(0), user32.GetSystemMetrics(1)
    return 0, 0


class _POINT(ctypes.Structure):
    _fields_ = [("x", ctypes.c_long), ("y", ctypes.c_long)]


def cursor_position():
    """Current cursor position on the desktop in pixels, or None."""
    if not IS_WINDOWS:
        return None
    pt = _POINT()
    if ctypes.windll.user32.GetCursorPos(ctypes.byref(pt)):
        return {"x": int(pt.x), "y": int(pt.y)}
    return None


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


def mouse_move_to(x, y, click=True, button="left"):
    """Moves the cursor to an absolute desktop pixel and optionally clicks.

    Coordinates are in the virtual desktop's pixel space, so they work on any
    display in a multi-monitor setup.
    """
    if not IS_WINDOWS:
        raise RuntimeError("mouse control is only implemented on Windows")
    displays = list_displays()
    flags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE
    if displays:
        left, top, width, height = _virtual_desktop(displays)
        if len(displays) > 1:
            flags |= MOUSEEVENTF_VIRTUALDESK
    else:
        width, height = screen_size()
        left = top = 0
    if width <= 0 or height <= 0:
        raise RuntimeError("could not read the screen size")
    px = max(left, min(int(round(float(x))), left + width - 1))
    py = max(top, min(int(round(float(y))), top + height - 1))
    # mouse_event absolute coordinates run 0..65535 across the mapped desktop.
    abs_x = int(round((px - left) * 65535 / max(1, width - 1)))
    abs_y = int(round((py - top) * 65535 / max(1, height - 1)))
    if click:
        if button == "right":
            down, up = MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP
        elif button in ("left", None, ""):
            down, up = MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP
        else:
            raise RuntimeError(f"unsupported button '{button}'")
    else:
        down = up = None
    with _mouse_lock:
        _mouse_event(flags, abs_x, abs_y)
        if down is not None:
            time.sleep(0.02)
            _mouse_event(down)
            time.sleep(0.02)
            _mouse_event(up)
    return f"moved to {px},{py}" + (f" and {button} clicked" if down is not None else "")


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
    if command == "move_to":
        return mouse_move_to(
            data.get("x", 0), data.get("y", 0),
            click=bool(data.get("click", True)),
            button=data.get("button", "left"),
        )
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
# Volume (Windows CoreAudio)
# --------------------------------------------------------------------------

AUDIO_SCRIPT = r'''
$ErrorActionPreference = "Stop"
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class PCAudio {
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    private class MMDeviceEnumeratorComObject { }

    [ComImport, Guid("870af99c-171d-4f9e-af0d-e63df40c2bc9")]
    private class PolicyConfigClient { }

    [StructLayout(LayoutKind.Sequential)]
    private struct PROPERTYKEY {
        public Guid fmtid;
        public uint pid;
    }

    [StructLayout(LayoutKind.Explicit, Size = 24)]
    private struct PROPVARIANT {
        [FieldOffset(0)] public ushort vt;
        [FieldOffset(8)] public IntPtr ptr;
    }

    [DllImport("ole32.dll")]
    private static extern int PropVariantClear(ref PROPVARIANT pvar);

    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDeviceEnumerator {
        int EnumAudioEndpoints(int dataFlow, int stateMask, out IMMDeviceCollection devices);
        int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice ppDevice);
    }

    [Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDeviceCollection {
        int GetCount(out int count);
        int Item(int index, out IMMDevice device);
    }

    [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDevice {
        int Activate(ref Guid iid, int dwClsCtx, IntPtr pActivationParams, [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
        int OpenPropertyStore(int stgmAccess, out IPropertyStore ppProperties);
        int GetId([MarshalAs(UnmanagedType.LPWStr)] out string ppstrId);
        int GetState(out int pdwState);
    }

    [Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPropertyStore {
        int GetCount(out int cProps);
        int GetAt(int iProp, out PROPERTYKEY pkey);
        int GetValue(ref PROPERTYKEY key, out PROPVARIANT pv);
        int SetValue(ref PROPERTYKEY key, ref PROPVARIANT propvar);
        int Commit();
    }

    [Guid("f8679f50-850a-41cf-9c72-430f290290c8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPolicyConfig {
        int _0(); int _1(); int _2(); int _3(); int _4();
        int _5(); int _6(); int _7(); int _8(); int _9();
        int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string wszDeviceId, int eRole);
        int SetEndpointVisibility(IntPtr p0, int p1);
    }

    [Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioEndpointVolume {
        int RegisterControlChangeNotify(IntPtr pNotify);
        int UnregisterControlChangeNotify(IntPtr pNotify);
        int GetChannelCount(out uint pnChannelCount);
        int SetMasterVolumeLevel(float fLevelDB, Guid pguidEventContext);
        int SetMasterVolumeLevelScalar(float fLevel, Guid pguidEventContext);
        int GetMasterVolumeLevel(out float pfLevelDB);
        int GetMasterVolumeLevelScalar(out float pfLevel);
    }

    private static IAudioEndpointVolume Volume() {
        var enumerator = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
        IMMDevice device;
        Marshal.ThrowExceptionForHR(enumerator.GetDefaultAudioEndpoint(0, 1, out device));
        Guid iid = typeof(IAudioEndpointVolume).GUID;
        object o;
        Marshal.ThrowExceptionForHR(device.Activate(ref iid, 23, IntPtr.Zero, out o));
        return (IAudioEndpointVolume)o;
    }

    public static float Get() {
        float level;
        Marshal.ThrowExceptionForHR(Volume().GetMasterVolumeLevelScalar(out level));
        return level;
    }

    public static void Set(float level) {
        Marshal.ThrowExceptionForHR(Volume().SetMasterVolumeLevelScalar(level, Guid.Empty));
    }

    public static string GetDefaultId() {
        var enumerator = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
        IMMDevice device;
        Marshal.ThrowExceptionForHR(enumerator.GetDefaultAudioEndpoint(0, 1, out device));
        string id;
        Marshal.ThrowExceptionForHR(device.GetId(out id));
        return id;
    }

    public static string ListOutputs() {
        var sb = new System.Text.StringBuilder();
        var enumerator = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
        IMMDeviceCollection collection;
        Marshal.ThrowExceptionForHR(enumerator.EnumAudioEndpoints(0, 1, out collection));
        int count;
        Marshal.ThrowExceptionForHR(collection.GetCount(out count));
        for (int i = 0; i < count; i++) {
            IMMDevice device;
            Marshal.ThrowExceptionForHR(collection.Item(i, out device));
            string id;
            Marshal.ThrowExceptionForHR(device.GetId(out id));
            string name = "";
            try {
                IPropertyStore store;
                if (device.OpenPropertyStore(0, out store) == 0) {
                    PROPERTYKEY key;
                    key.fmtid = new Guid("A45C254E-DF1C-4EFD-8020-67D146A850E0");
                    key.pid = 14;
                    PROPVARIANT pv;
                    if (store.GetValue(ref key, out pv) == 0) {
                        if (pv.vt == 31 && pv.ptr != IntPtr.Zero) {
                            name = Marshal.PtrToStringUni(pv.ptr) ?? "";
                        }
                        PropVariantClear(ref pv);
                    }
                }
            } catch { }
            if (i > 0) sb.Append("||");
            sb.Append(id).Append("::").Append(name);
        }
        return sb.ToString();
    }

    public static void SetDefault(string deviceId) {
        var policy = (IPolicyConfig)(new PolicyConfigClient());
        Marshal.ThrowExceptionForHR(policy.SetDefaultEndpoint(deviceId, 0));
        Marshal.ThrowExceptionForHR(policy.SetDefaultEndpoint(deviceId, 1));
        Marshal.ThrowExceptionForHR(policy.SetDefaultEndpoint(deviceId, 2));
    }
}
"@
function Send-Reply([string]$text) {
    [Console]::Out.WriteLine($text)
    [Console]::Out.Flush()
}
Send-Reply "READY"
while ($true) {
    $line = [Console]::In.ReadLine()
    if ($line -eq $null) { break }
    $line = $line.Trim()
    if ($line -eq "") { continue }
    try {
        if ($line -eq "get") {
            $value = [PCAudio]::Get()
            Send-Reply ("OK " + $value.ToString([System.Globalization.CultureInfo]::InvariantCulture))
        }
        elseif ($line.StartsWith("set ")) {
            $arg = [single]::Parse($line.Substring(4), [System.Globalization.CultureInfo]::InvariantCulture)
            [PCAudio]::Set($arg)
            Send-Reply "OK"
        }
        elseif ($line -eq "outputs") {
            Send-Reply ("OK " + [PCAudio]::ListOutputs())
        }
        elseif ($line -eq "defaultout") {
            Send-Reply ("OK " + [PCAudio]::GetDefaultId())
        }
        elseif ($line.StartsWith("setout ")) {
            [PCAudio]::SetDefault($line.Substring(7).Trim())
            Send-Reply "OK"
        }
        else {
            Send-Reply "ERR unknown command"
        }
    }
    catch {
        Send-Reply ("ERR " + $_.Exception.Message)
    }
}
'''


BRIGHTNESS_SCRIPT = r'''
$ErrorActionPreference = "Stop"
function Send-Reply([string]$text) {
    [Console]::Out.WriteLine($text)
    [Console]::Out.Flush()
}
Send-Reply "READY"
while ($true) {
    $line = [Console]::In.ReadLine()
    if ($line -eq $null) { break }
    $line = $line.Trim()
    if ($line -eq "") { continue }
    try {
        $monitor = Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightness -ErrorAction Stop | Select-Object -First 1
        if ($null -eq $monitor) {
            Send-Reply "NONE"
            continue
        }
        if ($line -eq "get") {
            Send-Reply ("OK " + [int]$monitor.CurrentBrightness)
        }
        elseif ($line.StartsWith("set ")) {
            $percent = [int]$line.Substring(4)
            $methods = Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightnessMethods -ErrorAction Stop | Select-Object -First 1
            if ($null -eq $methods) {
                Send-Reply "NONE"
                continue
            }
            Invoke-CimMethod -InputObject $methods -MethodName WmiSetBrightness -Arguments @{ Timeout = 1; Brightness = $percent } | Out-Null
            Send-Reply "OK"
        }
        else {
            Send-Reply "ERR unknown command"
        }
    }
    catch {
        if ($line -eq "get") {
            Send-Reply "NONE"
        }
        else {
            Send-Reply ("ERR " + $_.Exception.Message)
        }
    }
}
'''


class PowerShellBridge:
    """Runs a long-lived PowerShell helper script that answers line commands.

    The script prints "READY" when started, then one reply per stdin line:
    "OK", "OK <value>", "NONE" or "ERR <message>".
    """

    def __init__(self, script, name):
        self._script = script
        self._name = name
        self._lock = threading.Lock()
        self._proc = None
        self._script_path = None
        self._stderr_path = None

    def _start(self):
        if not IS_WINDOWS:
            raise RuntimeError(f"{self._name} control is only implemented on Windows")
        if self._script_path is None:
            fd, path = tempfile.mkstemp(prefix=f"pc-commander-{self._name}-", suffix=".ps1")
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(self._script)
            self._script_path = path
        if self._stderr_path is None:
            fd, err_path = tempfile.mkstemp(prefix=f"pc-commander-{self._name}-", suffix=".err")
            os.close(fd)
            self._stderr_path = err_path
        err_handle = open(self._stderr_path, "w", encoding="utf-8", errors="replace")
        try:
            self._proc = subprocess.Popen(
                ["powershell", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                 "-File", self._script_path],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=err_handle,
                text=True, encoding="utf-8", errors="replace",
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            )
        finally:
            err_handle.close()  # the child keeps its own copy of the handle
        ready = self._proc.stdout.readline().strip()
        if ready != "READY":
            self._kill()
            if ready.startswith("ERR "):
                raise RuntimeError(ready[4:])
            detail = self._stderr_text()
            if detail:
                raise RuntimeError(f"the {self._name} helper did not start: {detail}")
            raise RuntimeError(f"the {self._name} helper did not start")

    def _stderr_text(self):
        """The first line of the helper's error output, for startup failures."""
        if not self._stderr_path:
            return ""
        try:
            with open(self._stderr_path, "r", encoding="utf-8", errors="replace") as f:
                lines = [ln.strip() for ln in f.read().splitlines() if ln.strip()]
        except OSError:
            return ""
        if not lines:
            return ""
        text = " ".join(lines[:2])
        return text[:300]

    def _kill(self):
        proc = self._proc
        self._proc = None
        if proc is not None:
            try:
                proc.terminate()
            except Exception:
                pass

    def _command(self, line):
        """Sends one command and returns its reply, or None for "NONE"."""
        with self._lock:
            if self._proc is None or self._proc.poll() is not None:
                self._start()
            try:
                self._proc.stdin.write(line + "\n")
                self._proc.stdin.flush()
                reply = self._proc.stdout.readline()
            except Exception as e:
                self._kill()
                raise RuntimeError(f"the {self._name} helper failed: {e}")
            if not reply:
                self._kill()
                raise RuntimeError(f"the {self._name} helper stopped")
            reply = reply.strip()
            if reply == "NONE":
                return None
            if reply.startswith("ERR "):
                raise RuntimeError(reply[4:])
            if not reply.startswith("OK"):
                raise RuntimeError(f"unexpected reply from the {self._name} helper")
            return reply[2:].strip() if reply.startswith("OK ") else ""


class AudioBridge(PowerShellBridge):
    """Master output volume via Windows CoreAudio."""

    def __init__(self):
        super().__init__(AUDIO_SCRIPT, "audio")

    def get_volume(self):
        reply = self._command("get")
        if reply is None:
            raise RuntimeError("could not read the volume")
        try:
            return int(round(float(reply) * 100))
        except (TypeError, ValueError):
            raise RuntimeError("could not read the volume")

    def set_volume(self, percent):
        try:
            percent = int(round(float(percent)))
        except (TypeError, ValueError):
            raise RuntimeError("invalid volume")
        percent = max(0, min(percent, 100))
        self._command("set " + str(percent / 100))
        return percent

    def list_outputs(self):
        """Active playback devices as [{id, name}], in Windows' order."""
        reply = self._command("outputs") or ""
        devices = []
        for chunk in reply.split("||"):
            if not chunk:
                continue
            dev_id, _, name = chunk.partition("::")
            dev_id = dev_id.strip()
            if not dev_id:
                continue
            devices.append({"id": dev_id, "name": name.strip() or dev_id})
        return devices

    def default_output(self):
        return (self._command("defaultout") or "").strip()

    def set_output(self, device_id):
        device_id = (device_id or "").strip()
        if not device_id:
            raise RuntimeError("a device id is required")
        self._command("setout " + device_id)
        return device_id


class BrightnessUnavailable(RuntimeError):
    pass


class BrightnessBridge(PowerShellBridge):
    """Built-in display brightness via WMI; a desktop has no adjustable display."""

    def __init__(self):
        super().__init__(BRIGHTNESS_SCRIPT, "brightness")

    def get_brightness(self):
        """Returns 0-100, or None when the PC has no adjustable display."""
        reply = self._command("get")
        if reply is None:
            return None
        try:
            return max(0, min(int(round(float(reply))), 100))
        except (TypeError, ValueError):
            raise RuntimeError("could not read the brightness")

    def set_brightness(self, percent):
        try:
            percent = int(round(float(percent)))
        except (TypeError, ValueError):
            raise RuntimeError("invalid brightness")
        percent = max(0, min(percent, 100))
        reply = self._command("set " + str(percent))
        if reply is None:
            raise BrightnessUnavailable("this PC has no adjustable display")
        return percent


MEDIA_SCRIPT = r'''
$ErrorActionPreference = "Stop"
function Send-Reply([string]$text) {
    [Console]::Out.WriteLine($text)
    [Console]::Out.Flush()
}
try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    })[0]
    function Await($op, $type) {
        $task = $asTaskGeneric.MakeGenericMethod($type).Invoke($null, @($op))
        $task.Wait(-1) | Out-Null
        $task.Result
    }
    [void][Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType=WindowsRuntime]
    $managerType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]
    $propsType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties]
}
catch {
    Send-Reply "ERR the media session API needs Windows 10 1809 or newer"
    exit 1
}
Send-Reply "READY"
while ($true) {
    $line = [Console]::In.ReadLine()
    if ($line -eq $null) { break }
    $line = $line.Trim()
    if ($line -eq "") { continue }
    try {
        if ($line -eq "get") {
            $manager = Await ($managerType::RequestAsync()) $managerType
            $session = $manager.GetCurrentSession()
            if ($null -eq $session) {
                Send-Reply "NONE"
                continue
            }
            $props = Await ($session.TryGetMediaPropertiesAsync()) $propsType
            $title = $props.Title
            if ($null -eq $title) { $title = "" }
            $artist = $props.Artist
            if ($null -eq $artist) { $artist = "" }
            if ($title -eq "" -and $artist -eq "") {
                Send-Reply "NONE"
                continue
            }
            Send-Reply ("OK " + $title + "::" + $artist)
        }
        else {
            Send-Reply "ERR unknown command"
        }
    }
    catch {
        Send-Reply ("ERR " + $_.Exception.Message)
    }
}
'''


class MediaBridge(PowerShellBridge):
    """Title and artist of the current Windows media session."""

    def __init__(self):
        super().__init__(MEDIA_SCRIPT, "media")
        self._last = None
        self._last_at = 0.0

    def now_playing(self):
        """Returns {title, artist} or None when nothing is playing."""
        now = time.monotonic()
        if now - self._last_at < 1.0:
            return self._last
        self._last_at = now
        try:
            reply = self._command("get")
        except Exception:
            self._last = None
            return None
        if reply is None:
            self._last = None
            return None
        title, _, artist = reply.partition("::")
        title = title.strip()
        artist = artist.strip()
        if not title and not artist:
            self._last = None
            return None
        self._last = {"title": title, "artist": artist}
        return self._last


CAPTURE_SCRIPT = r'''
$ErrorActionPreference = "Stop"
function Send-Reply([string]$text) {
    [Console]::Out.WriteLine($text)
    [Console]::Out.Flush()
}
try {
    Add-Type -AssemblyName System.Drawing
    $jpeg = [System.Drawing.Imaging.ImageFormat]::Jpeg
}
catch {
    Send-Reply ("ERR could not load System.Drawing: " + $_.Exception.Message)
    exit 1
}
Send-Reply "READY"
while ($true) {
    $line = [Console]::In.ReadLine()
    if ($line -eq $null) { break }
    $line = $line.Trim()
    if ($line -eq "") { continue }
    $bmp = $null
    $final = $null
    $g = $null
    $g2 = $null
    $ms = $null
    try {
        if ($line.StartsWith("shot ")) {
            $parts = $line.Split(" ")
            $x = [int]$parts[1]
            $y = [int]$parts[2]
            $w = [int]$parts[3]
            $h = [int]$parts[4]
            $bmp = [System.Drawing.Bitmap]::new($w, $h)
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            $g.CopyFromScreen($x, $y, 0, 0, $bmp.Size)
            $g.Dispose()
            $g = $null
            $final = $bmp
            if ($w -gt 1920) {
                $targetH = [int][math]::Round($h * 1920.0 / $w)
                $final = [System.Drawing.Bitmap]::new(1920, $targetH)
                $g2 = [System.Drawing.Graphics]::FromImage($final)
                $g2.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $g2.DrawImage($bmp, 0, 0, 1920, $targetH)
                $g2.Dispose()
                $g2 = $null
            }
            $ms = [System.IO.MemoryStream]::new()
            $final.Save($ms, $jpeg)
            $b64 = [Convert]::ToBase64String($ms.ToArray())
            Send-Reply ("OK " + $b64)
        }
        else {
            Send-Reply "ERR unknown command"
        }
    }
    catch {
        Send-Reply ("ERR " + $_.Exception.Message)
    }
    finally {
        if ($ms) { $ms.Dispose() }
        if ($final -and ($final -ne $bmp)) { $final.Dispose() }
        if ($g) { $g.Dispose() }
        if ($g2) { $g2.Dispose() }
        if ($bmp) { $bmp.Dispose() }
    }
}
'''


class CaptureBridge(PowerShellBridge):
    """Kept-alive System.Drawing capture helper, so live screen frames are fast
    instead of spawning PowerShell for every screenshot."""

    def __init__(self):
        super().__init__(CAPTURE_SCRIPT, "capture")
        self._failing_until = 0.0
        self._fail_lock = threading.Lock()

    def capture(self, x, y, width, height, quality=65):
        now = time.monotonic()
        with self._fail_lock:
            backing_off = now < self._failing_until
        if backing_off:
            raise RuntimeError("the capture helper is unavailable")
        try:
            reply = self._command(f"shot {int(x)} {int(y)} {int(width)} {int(height)} {int(quality)}")
            if not reply:
                raise RuntimeError("screenshot failed")
            return base64.b64decode(reply)
        except Exception:
            # Don't pay the startup cost again for a minute; the caller can
            # fall back to a one-shot capture in the meantime.
            with self._fail_lock:
                self._failing_until = time.monotonic() + 60.0
            raise


def _capture_screenshot_oneshot(x, y, w, h):
    """One-off PowerShell capture, used when the persistent helper is down."""
    script = (
        "Add-Type -AssemblyName System.Drawing;"
        f"$bmp=[System.Drawing.Bitmap]::new({w},{h});"
        "$g=[System.Drawing.Graphics]::FromImage($bmp);"
        f"$g.CopyFromScreen({x},{y},0,0,$bmp.Size);"
        "$ms=[System.IO.MemoryStream]::new();"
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
    return base64.b64decode(raw)


# --------------------------------------------------------------------------
# Clipboard
# --------------------------------------------------------------------------

CF_UNICODETEXT = 13
GMEM_MOVEABLE = 0x0002
_clipboard_lock = threading.Lock()


def _clipboard_api():
    user32 = ctypes.windll.user32
    kernel32 = ctypes.windll.kernel32
    kernel32.GlobalAlloc.restype = ctypes.c_void_p
    kernel32.GlobalAlloc.argtypes = [ctypes.c_uint, ctypes.c_size_t]
    kernel32.GlobalLock.restype = ctypes.c_void_p
    kernel32.GlobalLock.argtypes = [ctypes.c_void_p]
    kernel32.GlobalUnlock.argtypes = [ctypes.c_void_p]
    kernel32.GlobalFree.restype = ctypes.c_void_p
    kernel32.GlobalFree.argtypes = [ctypes.c_void_p]
    user32.GetClipboardData.restype = ctypes.c_void_p
    user32.GetClipboardData.argtypes = [ctypes.c_uint]
    user32.SetClipboardData.restype = ctypes.c_void_p
    user32.SetClipboardData.argtypes = [ctypes.c_uint, ctypes.c_void_p]
    return user32, kernel32


def _open_clipboard(user32):
    for _ in range(20):
        if user32.OpenClipboard(None):
            return
        time.sleep(0.05)
    raise RuntimeError("the clipboard is busy, try again")


def read_clipboard():
    """Returns the text currently on the Windows clipboard."""
    if not IS_WINDOWS:
        raise RuntimeError("the clipboard is only implemented on Windows")
    user32, kernel32 = _clipboard_api()
    with _clipboard_lock:
        _open_clipboard(user32)
        try:
            handle = user32.GetClipboardData(CF_UNICODETEXT)
            if not handle:
                return ""
            ptr = kernel32.GlobalLock(handle)
            if not ptr:
                return ""
            try:
                return ctypes.wstring_at(ptr)
            finally:
                kernel32.GlobalUnlock(handle)
        finally:
            user32.CloseClipboard()


def write_clipboard(text):
    """Puts text onto the Windows clipboard."""
    if not IS_WINDOWS:
        raise RuntimeError("the clipboard is only implemented on Windows")
    if not isinstance(text, str):
        raise RuntimeError("text must be a string")
    if len(text) > 100_000:
        raise RuntimeError("text is too long (max 100000 characters)")
    user32, kernel32 = _clipboard_api()
    buffer = ctypes.create_unicode_buffer(text)
    size = ctypes.sizeof(buffer)
    with _clipboard_lock:
        handle = kernel32.GlobalAlloc(GMEM_MOVEABLE, size)
        if not handle:
            raise RuntimeError("could not allocate clipboard memory")
        ptr = kernel32.GlobalLock(handle)
        if not ptr:
            kernel32.GlobalFree(handle)
            raise RuntimeError("could not lock clipboard memory")
        ctypes.memmove(ptr, buffer, size)
        kernel32.GlobalUnlock(handle)
        try:
            _open_clipboard(user32)
        except Exception:
            kernel32.GlobalFree(handle)
            raise
        try:
            user32.EmptyClipboard()
            if not user32.SetClipboardData(CF_UNICODETEXT, handle):
                raise RuntimeError("could not set the clipboard")
            handle = None  # the clipboard owns the memory now
        finally:
            user32.CloseClipboard()
            if handle:
                kernel32.GlobalFree(handle)
    return f"copied {len(text)} characters"


class ClipboardHistory:
    """Remembers recent clipboard texts, newest first, without duplicates."""

    def __init__(self, limit=20):
        self._lock = threading.Lock()
        self._limit = limit
        self._entries = []
        self._next_id = 1

    def add(self, text, source):
        if not isinstance(text, str) or not text.strip():
            return
        with self._lock:
            self._entries = [e for e in self._entries if e["text"] != text]
            self._entries.insert(0, {
                "id": self._next_id,
                "text": text,
                "time": time.time(),
                "source": source,
            })
            self._next_id += 1
            del self._entries[self._limit:]

    def recent(self, limit=None):
        try:
            limit = int(limit) if limit is not None else self._limit
        except (TypeError, ValueError):
            limit = self._limit
        limit = max(1, min(limit, self._limit))
        with self._lock:
            return [dict(e) for e in self._entries[:limit]]


# --------------------------------------------------------------------------
# Startup apps
# --------------------------------------------------------------------------

APPROVED_ENABLED = bytes([2]) + b"\x00" * 11
APPROVED_DISABLED = bytes([3]) + b"\x00" * 11
_APPROVED_BASE = r"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved"

_RUN_SOURCES = [
    ("hkcu-run", "HKCU", r"Software\Microsoft\Windows\CurrentVersion\Run", "Run"),
    ("hklm-run", "HKLM", r"Software\Microsoft\Windows\CurrentVersion\Run", "Run"),
    ("hklm-run32", "HKLM", r"Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run", "Run32"),
]


def _startup_folders():
    appdata = os.environ.get("APPDATA", "")
    programdata = os.environ.get("PROGRAMDATA", "")
    return [
        ("user-startup", "HKCU",
         os.path.join(appdata, r"Microsoft\Windows\Start Menu\Programs\Startup")),
        ("common-startup", "HKLM",
         os.path.join(programdata, r"Microsoft\Windows\Start Menu\Programs\Startup")),
    ]


def _hive_handle(name):
    return winreg.HKEY_CURRENT_USER if name == "HKCU" else winreg.HKEY_LOCAL_MACHINE


def _read_approved(hive, subkey, name):
    """True when approved-enabled, False when approved-disabled, None if unset."""
    try:
        with winreg.OpenKey(_hive_handle(hive), subkey) as key:
            data, _ = winreg.QueryValueEx(key, name)
    except OSError:
        return None
    if isinstance(data, bytes) and data:
        return data[0] < 3
    return None


def _write_approved(hive, subkey, name, enabled):
    with winreg.CreateKey(_hive_handle(hive), subkey) as key:
        winreg.SetValueEx(
            key, name, 0, winreg.REG_BINARY,
            APPROVED_ENABLED if enabled else APPROVED_DISABLED,
        )


def startup_entries():
    """Lists the programs Windows starts at login, with their enabled state."""
    if not IS_WINDOWS or winreg is None:
        raise RuntimeError("startup apps are only implemented on Windows")
    entries = []
    for eid, hive, path, approved_sub in _RUN_SOURCES:
        approved = _APPROVED_BASE + "\\" + approved_sub
        try:
            with winreg.OpenKey(_hive_handle(hive), path) as key:
                index = 0
                while True:
                    try:
                        name, value, _ = winreg.EnumValue(key, index)
                    except OSError:
                        break
                    index += 1
                    state = _read_approved(hive, approved, name)
                    entries.append({
                        "id": f"{eid}:{name}",
                        "name": name,
                        "command": str(value),
                        "location": approved_sub,
                        "source": "user" if hive == "HKCU" else "machine",
                        "enabled": True if state is None else state,
                    })
        except OSError:
            continue

    approved = _APPROVED_BASE + r"\StartupFolder"
    for fid, hive, folder in _startup_folders():
        if not folder or not os.path.isdir(folder):
            continue
        try:
            names = sorted(os.listdir(folder))
        except OSError:
            continue
        for name in names:
            full = os.path.join(folder, name)
            if name.lower() == "desktop.ini" or not os.path.isfile(full):
                continue
            state = _read_approved(hive, approved, name)
            entries.append({
                "id": f"{fid}:{name}",
                "name": os.path.splitext(name)[0],
                "command": full,
                "location": "StartupFolder",
                "source": "user" if hive == "HKCU" else "machine",
                "enabled": True if state is None else state,
            })

    entries.sort(key=lambda e: e["name"].lower())
    return entries


def set_startup_enabled(entry_id, enabled):
    """Enables or disables one startup entry through the StartupApproved keys."""
    if not IS_WINDOWS or winreg is None:
        raise RuntimeError("startup apps are only implemented on Windows")
    entry_id = str(entry_id or "")
    if ":" not in entry_id:
        raise RuntimeError("invalid startup entry")
    source_id, name = entry_id.split(":", 1)
    enabled = bool(enabled)

    for eid, hive, path, approved_sub in _RUN_SOURCES:
        if eid != source_id:
            continue
        exists = False
        try:
            with winreg.OpenKey(_hive_handle(hive), path) as key:
                winreg.QueryValueEx(key, name)
                exists = True
        except OSError:
            exists = False
        if not exists:
            raise RuntimeError("that startup entry no longer exists")
        approved = _APPROVED_BASE + "\\" + approved_sub
        try:
            _write_approved(hive, approved, name, enabled)
        except PermissionError:
            raise RuntimeError("run the agent as administrator to change this startup item")
        except OSError as e:
            raise RuntimeError(str(e))
        return enabled

    for fid, hive, folder in _startup_folders():
        if fid != source_id:
            continue
        if not os.path.isfile(os.path.join(folder, name)):
            raise RuntimeError("that startup entry no longer exists")
        approved = _APPROVED_BASE + r"\StartupFolder"
        try:
            _write_approved(hive, approved, name, enabled)
        except PermissionError:
            raise RuntimeError("run the agent as administrator to change this startup item")
        except OSError as e:
            raise RuntimeError(str(e))
        return enabled

    raise RuntimeError("that startup entry was not found")


# --------------------------------------------------------------------------
# Recycle Bin
# --------------------------------------------------------------------------

class _SHQUERYRBINFO(ctypes.Structure):
    _fields_ = [
        ("cbSize", ctypes.c_uint32),
        ("i64Size", ctypes.c_int64),
        ("i64NumItems", ctypes.c_int64),
    ]


SHERB_NOCONFIRMATION = 0x00000001
SHERB_NOPROGRESSUI = 0x00000002
SHERB_NOSOUND = 0x00000004


def empty_recycle_bin():
    """Empties the Recycle Bin and returns (items_removed, bytes_freed)."""
    if not IS_WINDOWS:
        raise RuntimeError("the Recycle Bin is only implemented on Windows")
    info = _SHQUERYRBINFO()
    info.cbSize = ctypes.sizeof(_SHQUERYRBINFO)
    if ctypes.windll.shell32.SHQueryRecycleBinW(None, ctypes.byref(info)) != 0:
        raise RuntimeError("could not read the Recycle Bin")
    count = int(info.i64NumItems)
    size = int(info.i64Size)
    if count <= 0:
        return 0, 0
    flags = SHERB_NOCONFIRMATION | SHERB_NOPROGRESSUI | SHERB_NOSOUND
    if ctypes.windll.shell32.SHEmptyRecycleBinW(None, None, flags) != 0:
        raise RuntimeError("could not empty the Recycle Bin")
    return count, size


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


def zip_directory(folder):
    """Zips a folder into a temporary file and returns (temp_path, zip_name)."""
    real = _allowed_real_path(folder)
    if not os.path.isdir(real):
        raise RuntimeError("not a folder")
    name = os.path.basename(real.rstrip("\\/")) or "folder"
    fd, tmp = tempfile.mkstemp(prefix="pc-commander-zip-", suffix=".zip")
    os.close(fd)
    base = os.path.dirname(real)
    try:
        with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, allowZip64=True) as archive:
            for current, dirs, files in os.walk(real):
                for fname in sorted(files):
                    full = os.path.join(current, fname)
                    rel = os.path.relpath(full, base)
                    try:
                        archive.write(full, rel)
                    except OSError:
                        continue
    except Exception:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise
    return tmp, name + ".zip"


def read_file_for_download(path):
    real = _allowed_real_path(path)
    if not os.path.isfile(real):
        raise RuntimeError("not a file")
    with open(real, "rb") as f:
        return f.read(), os.path.basename(real)


TEXT_PREVIEW_MAX_BYTES = 256 * 1024


def preview_text_file(path, max_bytes=TEXT_PREVIEW_MAX_BYTES):
    """Returns the start of a text file, capped so the phone never pulls it whole."""
    real = _allowed_real_path(path)
    if not os.path.isfile(real):
        raise RuntimeError("not a file")
    try:
        max_bytes = int(max_bytes)
    except (TypeError, ValueError):
        max_bytes = TEXT_PREVIEW_MAX_BYTES
    max_bytes = max(1, min(max_bytes, TEXT_PREVIEW_MAX_BYTES))
    size = os.path.getsize(real)
    with open(real, "rb") as f:
        raw = f.read(max_bytes)
    if b"\x00" in raw[:4096]:
        raise RuntimeError("that file is not text")
    return {
        "name": os.path.basename(real),
        "size": size,
        "truncated": size > len(raw),
        "text": raw.decode("utf-8", errors="replace"),
    }


TEXT_SAVE_MAX_BYTES = 512 * 1024


def write_text_file(path, text):
    """Overwrites a text file under the file roots, keeping a .bak copy of the old one."""
    real = _allowed_real_path(path)
    if not os.path.isfile(real):
        raise RuntimeError("that file no longer exists")
    if not isinstance(text, str):
        raise RuntimeError("text is required")
    data = text.encode("utf-8")
    if len(data) > TEXT_SAVE_MAX_BYTES:
        raise RuntimeError(f"the text is too large to save (max {TEXT_SAVE_MAX_BYTES // 1024} KB)")
    if b"\x00" in data[:4096]:
        raise RuntimeError("the text contains null characters")
    backup = real + ".bak"
    try:
        shutil.copy2(real, backup)
    except Exception as e:
        raise RuntimeError(f"could not back up the file before saving: {e}")
    tmp = real + ".tmp"
    try:
        with open(tmp, "wb") as f:
            f.write(data)
        os.replace(tmp, real)
    except Exception:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise
    return {
        "name": os.path.basename(real),
        "size": len(data),
        "backup": os.path.basename(backup),
    }


def rename_entry(path, new_name):
    """Renames a file or folder inside the configured file roots."""
    real = _allowed_real_path(path)
    if not os.path.exists(real):
        raise RuntimeError("that file or folder no longer exists")
    clean = _clean_upload_name(new_name)
    current = os.path.basename(real)
    if clean == current:
        return {"name": current, "path": real}
    parent = os.path.dirname(real)
    target = os.path.join(parent, clean)
    if not _within_any_root(target):
        raise PermissionError("that path is outside the configured file roots")
    if any(os.path.normcase(real) == os.path.normcase(r) for r in _file_roots()):
        raise RuntimeError("a configured file root can't be renamed")
    if os.path.exists(target) and os.path.normcase(target) != os.path.normcase(real):
        raise RuntimeError(f"an item named '{clean}' already exists in that folder")
    try:
        os.rename(real, target)
    except OSError as e:
        raise RuntimeError(str(e))
    return {"name": clean, "path": target}


def create_folder(path, name):
    """Creates a new folder inside a folder under the configured file roots."""
    parent = _allowed_real_path(path)
    if not os.path.isdir(parent):
        raise RuntimeError("the destination is not a folder")
    clean = _clean_upload_name(name)
    target = os.path.join(parent, clean)
    if not _within_any_root(target):
        raise PermissionError("that path is outside the configured file roots")
    if os.path.exists(target):
        raise RuntimeError(f"an item named '{clean}' already exists in that folder")
    try:
        os.mkdir(target)
    except OSError as e:
        raise RuntimeError(str(e))
    return {"name": clean, "path": target, "folder": parent}


def move_entry(path, destination):
    """Moves a file or folder into another folder inside the file roots."""
    real = _allowed_real_path(path)
    if not os.path.exists(real):
        raise RuntimeError("that file or folder no longer exists")
    dest = _allowed_real_path(destination)
    if not os.path.isdir(dest):
        raise RuntimeError("the chosen destination is not a folder")
    if any(os.path.normcase(real) == os.path.normcase(r) for r in _file_roots()):
        raise RuntimeError("a configured file root can't be moved")
    name = os.path.basename(real)
    if os.path.normcase(os.path.dirname(real)) == os.path.normcase(dest):
        raise RuntimeError("that item is already in that folder")
    if os.path.isdir(real):
        dest_key = os.path.normcase(dest).rstrip(os.sep)
        src_key = os.path.normcase(real).rstrip(os.sep)
        if dest_key == src_key or dest_key.startswith(src_key + os.sep):
            raise RuntimeError("a folder can't be moved inside itself")
    target = os.path.join(dest, name)
    if not _within_any_root(target):
        raise PermissionError("that path is outside the configured file roots")
    if os.path.exists(target) and os.path.normcase(target) != os.path.normcase(real):
        raise RuntimeError(f"an item named '{name}' already exists in that folder")
    try:
        try:
            os.rename(real, target)
        except OSError:
            # Different drives can't be renamed; shutil.move copies then removes.
            shutil.move(real, target)
    except OSError as e:
        raise RuntimeError(str(e))
    return {"name": name, "path": target, "folder": dest}


def delete_entry(path):
    """Deletes a file or folder inside the configured file roots."""
    real = _allowed_real_path(path)
    if not os.path.exists(real):
        raise RuntimeError("that file or folder no longer exists")
    if any(os.path.normcase(real) == os.path.normcase(r) for r in _file_roots()):
        raise RuntimeError("a configured file root can't be deleted")
    name = os.path.basename(real)
    is_dir = os.path.isdir(real)
    try:
        if is_dir:
            shutil.rmtree(real)
        else:
            os.remove(real)
    except OSError as e:
        raise RuntimeError(str(e))
    return {"name": name, "path": real, "is_dir": is_dir}


SEARCH_RESULT_CAP = 200
SEARCH_MAX_ENTRIES = 60_000
SEARCH_MAX_SECONDS = 10.0

DISK_USAGE_MAX_SECONDS = 10.0
DISK_USAGE_MAX_DEPTH = 8
DISK_USAGE_TOP = 25


def _dir_size(path, max_depth, deadline):
    """Sum of file sizes below path; returns (size, cut_short)."""
    if max_depth <= 0:
        return 0, True
    total = 0
    cut = False
    try:
        entries = list(os.scandir(path))
    except OSError:
        return 0, False
    for entry in entries:
        if time.monotonic() > deadline:
            return total, True
        try:
            if entry.is_dir(follow_symlinks=False):
                sub, sub_cut = _dir_size(entry.path, max_depth - 1, deadline)
                total += sub
                if sub_cut:
                    cut = True
            elif entry.is_file(follow_symlinks=False):
                total += entry.stat(follow_symlinks=False).st_size
        except OSError:
            continue
    return total, cut


def folder_usage(path):
    """Sizes of the biggest entries directly inside a folder under the roots."""
    real = _allowed_real_path(path)
    if not os.path.isdir(real):
        raise RuntimeError("not a folder")
    deadline = time.monotonic() + DISK_USAGE_MAX_SECONDS
    truncated = False
    entries = []
    try:
        scanned = list(os.scandir(real))
    except PermissionError:
        raise RuntimeError("not allowed to read that folder")
    for entry in scanned:
        if time.monotonic() > deadline:
            truncated = True
            break
        try:
            if entry.is_dir(follow_symlinks=False):
                size, cut = _dir_size(entry.path, DISK_USAGE_MAX_DEPTH, deadline)
                if cut:
                    truncated = True
                entries.append({
                    "name": entry.name, "path": entry.path, "is_dir": True, "size": size,
                })
            elif entry.is_file(follow_symlinks=False):
                entries.append({
                    "name": entry.name,
                    "path": entry.path,
                    "is_dir": False,
                    "size": entry.stat(follow_symlinks=False).st_size,
                })
        except OSError:
            continue
    total = sum(e["size"] for e in entries)
    entries.sort(key=lambda e: e["size"], reverse=True)
    shown = entries[:DISK_USAGE_TOP]
    if len(entries) > DISK_USAGE_TOP:
        truncated = True
    return {
        "path": real,
        "name": os.path.basename(real.rstrip("\\/")) or real,
        "total": total,
        "entries": shown,
        "truncated": truncated,
    }


def search_files(query, limit=50):
    """Finds files and folders whose name contains query, under the file roots."""
    query = (query or "").strip()
    if not query:
        raise RuntimeError("a search query is required")
    try:
        limit = int(limit)
    except (TypeError, ValueError):
        limit = 50
    limit = max(1, min(limit, SEARCH_RESULT_CAP))
    needle = query.lower()
    started = time.monotonic()
    visited = 0
    items = []
    truncated = False

    for root in _file_roots():
        if truncated:
            break
        if not os.path.isdir(root):
            continue
        for current, dirs, files in os.walk(root, followlinks=False):
            visited += len(dirs) + len(files)
            if visited > SEARCH_MAX_ENTRIES or time.monotonic() - started > SEARCH_MAX_SECONDS:
                truncated = True
                break
            for name, is_dir in [(d, True) for d in dirs] + [(f, False) for f in files]:
                if needle not in name.lower():
                    continue
                path = os.path.join(current, name)
                try:
                    st = os.stat(path)
                except OSError:
                    st = None
                items.append({
                    "name": name,
                    "path": path,
                    "folder": current,
                    "is_dir": is_dir,
                    "size": 0 if is_dir or st is None else st.st_size,
                    "modified": st.st_mtime if st is not None else 0.0,
                })
                if len(items) >= limit:
                    truncated = True
                    break
            if truncated:
                break

    items.sort(key=lambda e: (not e["is_dir"], e["name"].lower()))
    return {"query": query, "items": items, "truncated": truncated}


CONTENT_SEARCH_MAX_FILE_BYTES = 512 * 1024
CONTENT_SEARCH_MAX_TOTAL_BYTES = 8 * 1024 * 1024
CONTENT_SEARCH_MAX_SECONDS = 15.0
CONTENT_SEARCH_EXTENSIONS = {
    ".txt", ".md", ".markdown", ".log", ".json", ".xml", ".yaml", ".yml", ".csv", ".tsv",
    ".ini", ".cfg", ".conf", ".toml", ".js", ".ts", ".jsx", ".tsx", ".swift", ".py", ".sh",
    ".bat", ".cmd", ".ps1", ".html", ".htm", ".css", ".sql", ".rst",
}


def _looks_binary(raw):
    return b"\x00" in raw[:4096]


def _make_snippet(text, index, length):
    """One cleaned line around the hit, trimmed to roughly 200 characters."""
    line_start = text.rfind("\n", 0, index) + 1
    line_end = text.find("\n", index)
    if line_end == -1:
        line_end = len(text)
    line = " ".join(text[line_start:line_end].split())
    needle = text[index:index + length].lower()
    pos = line.lower().find(needle)
    if pos < 0:
        pos = 0
    if len(line) > 180:
        begin = max(0, pos - 50)
        end = min(len(line), pos + length + 110)
        snippet = ("…" if begin > 0 else "") + line[begin:end] + ("…" if end < len(line) else "")
    else:
        snippet = line
    return snippet[:220]


def search_file_contents(query, limit=50):
    """Finds text files whose contents contain query, under the file roots."""
    query = (query or "").strip()
    if not query:
        raise RuntimeError("a search query is required")
    if len(query) > 200:
        raise RuntimeError("the search text is too long (max 200 characters)")
    try:
        limit = int(limit)
    except (TypeError, ValueError):
        limit = 50
    limit = max(1, min(limit, SEARCH_RESULT_CAP))
    needle = query.lower()
    started = time.monotonic()
    total_read = 0
    visited = 0
    items = []
    truncated = False

    for root in _file_roots():
        if truncated:
            break
        if not os.path.isdir(root):
            continue
        for current, dirs, files in os.walk(root, followlinks=False):
            if truncated:
                break
            for name in files:
                visited += 1
                if visited > SEARCH_MAX_ENTRIES or time.monotonic() - started > CONTENT_SEARCH_MAX_SECONDS:
                    truncated = True
                    break
                if os.path.splitext(name)[1].lower() not in CONTENT_SEARCH_EXTENSIONS:
                    continue
                path = os.path.join(current, name)
                try:
                    st = os.stat(path)
                except OSError:
                    continue
                if st.st_size <= 0:
                    continue
                read_cap = min(st.st_size, CONTENT_SEARCH_MAX_FILE_BYTES)
                if total_read + read_cap > CONTENT_SEARCH_MAX_TOTAL_BYTES:
                    truncated = True
                    break
                try:
                    with open(path, "rb") as f:
                        raw = f.read(read_cap)
                except OSError:
                    continue
                total_read += len(raw)
                if _looks_binary(raw):
                    continue
                text = raw.decode("utf-8", errors="replace")
                idx = text.lower().find(needle)
                if idx < 0:
                    continue
                items.append({
                    "name": name,
                    "path": path,
                    "folder": current,
                    "is_dir": False,
                    "size": st.st_size,
                    "modified": st.st_mtime,
                    "line": text.count("\n", 0, idx) + 1,
                    "snippet": _make_snippet(text, idx, len(query)),
                })
                if len(items) >= limit:
                    truncated = True
                    break
    return {"query": query, "items": items, "truncated": truncated}


MAX_UPLOAD_BYTES = 100 * 1024 * 1024
_BAD_FILENAME_CHARS = set('<>:"|?*')


def _clean_upload_name(name):
    name = os.path.basename((name or "").replace("\\", "/").strip())
    if not name or name in (".", ".."):
        raise RuntimeError("a file name is required")
    if len(name) > 200:
        raise RuntimeError("the file name is too long")
    if any(ch in _BAD_FILENAME_CHARS or ord(ch) < 32 for ch in name):
        raise RuntimeError("the file name contains characters that are not allowed")
    return name


def save_upload(folder, name, body, unique=False):
    """Writes an uploaded file into a folder inside the configured file roots.

    With unique=True an existing file is never overwritten: a numbered name
    like "Scan (2).pdf" is chosen instead.
    """
    clean = _clean_upload_name(name)
    root = _allowed_real_path(folder or "")
    if not os.path.isdir(root):
        raise RuntimeError("not a folder")
    target = os.path.join(root, clean)
    if not _within_any_root(target):
        raise PermissionError("that path is outside the configured file roots")
    if unique and os.path.exists(target):
        base, ext = os.path.splitext(clean)
        counter = 2
        while True:
            candidate = f"{base} ({counter}){ext}"
            candidate_path = os.path.join(root, candidate)
            if not os.path.exists(candidate_path) and _within_any_root(candidate_path):
                clean = candidate
                target = candidate_path
                break
            counter += 1
    tmp_path = None
    try:
        fd, tmp_path = tempfile.mkstemp(dir=root, prefix=".pc-upload-", suffix=".part")
        with os.fdopen(fd, "wb") as f:
            f.write(body)
        os.replace(tmp_path, target)
        tmp_path = None
    finally:
        if tmp_path and os.path.exists(tmp_path):
            try:
                os.remove(tmp_path)
            except OSError:
                pass
    return {"name": clean, "path": target, "size": len(body)}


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
# Keep awake
# --------------------------------------------------------------------------

ES_CONTINUOUS = 0x80000000
ES_SYSTEM_REQUIRED = 0x00000001


class KeepAwake:
    """Keeps the PC out of sleep while enabled.

    SetThreadExecutionState applies to the calling thread, so the state is held
    on a dedicated thread for as long as the toggle is on and released when it
    is switched off or the agent exits.
    """

    def __init__(self):
        self._lock = threading.Lock()
        self._event = None
        self._active = False
        self._since = None

    def set(self, on):
        if not IS_WINDOWS:
            raise RuntimeError("keep-awake is only implemented on Windows")
        with self._lock:
            if on and not self._active:
                event = threading.Event()
                self._event = event
                self._active = True
                self._since = time.time()
                threading.Thread(target=self._hold, args=(event,), daemon=True).start()
            elif not on and self._active:
                event = self._event
                self._event = None
                self._active = False
                self._since = None
                if event is not None:
                    event.set()
        return self.status()

    def _hold(self, event):
        try:
            ctypes.windll.kernel32.SetThreadExecutionState(
                ES_CONTINUOUS | ES_SYSTEM_REQUIRED)
        except Exception as e:
            print(f"[keep-awake] could not keep the PC awake: {e}")
            with self._lock:
                if self._event is event:
                    self._event = None
                    self._active = False
                    self._since = None
            return
        event.wait()
        try:
            ctypes.windll.kernel32.SetThreadExecutionState(ES_CONTINUOUS)
        except Exception:
            pass

    def status(self):
        with self._lock:
            return {"active": self._active, "since": self._since}


# --------------------------------------------------------------------------
# Activity log
# --------------------------------------------------------------------------

class ActivityLog:
    """Recent actions taken from the phone, kept in memory (oldest first)."""

    def __init__(self, limit=100):
        self._lock = threading.Lock()
        self._limit = limit
        self._entries = []
        self._next_id = 1

    def record(self, action, ok, detail=None):
        now = time.time()
        with self._lock:
            last = self._entries[-1] if self._entries else None
            if (last is not None and last["action"] == action
                    and last["ok"] == bool(ok) and now - last["time"] < 3.0):
                # Repeated identical actions (a drag, held-down keys) collapse
                # into one row instead of flooding the log.
                last["time"] = now
                last["detail"] = detail
                return
            self._entries.append({
                "id": self._next_id,
                "time": now,
                "action": action,
                "ok": bool(ok),
                "detail": detail,
            })
            self._next_id += 1
            if len(self._entries) > self._limit:
                del self._entries[:-self._limit]

    def recent(self, limit=50):
        try:
            limit = int(limit)
        except (TypeError, ValueError):
            limit = 50
        limit = max(1, min(limit, self._limit))
        with self._lock:
            items = list(self._entries[-limit:])
        items.reverse()  # newest first
        return items


def _activity_label(path, data):
    """A short description of the action a POST carries, for the activity log."""
    if path == "/api/agent/update":
        return "update the agent"
    if path == "/api/action":
        return str(data.get("action") or "action")
    if path == "/api/processes/kill":
        name = data.get("name")
        pid = data.get("pid")
        return f"end process {name} ({pid})" if name else f"end process {pid}"
    if path == "/api/mouse":
        command = str(data.get("command", ""))
        if command == "click":
            return f"{data.get('button') or 'left'} click"
        if command == "scroll":
            return "scroll"
        if command == "move":
            return "move cursor"
        if command == "move_to":
            return "click on screen" if data.get("click", True) else "move cursor"
        return "mouse"
    if path == "/api/keyboard":
        command = str(data.get("command", ""))
        if command == "text":
            return "type text"
        if command == "key":
            mods = [str(m).lower() for m in (data.get("modifiers") or [])]
            return "press " + "+".join(mods + [str(data.get("key", ""))])
        return "keyboard"
    if path == "/api/timer":
        return (f"{data.get('action', '')} timer").strip()
    if path == "/api/timer/cancel":
        return "cancel timer"
    if path == "/api/awake":
        return "keep awake on" if data.get("on") else "keep awake off"
    if path == "/api/clipboard":
        return "send to PC clipboard"
    if path == "/api/volume":
        return f"set volume to {data.get('volume', '')}%"
    if path == "/api/audio/outputs":
        return "switch audio output"
    if path == "/api/brightness":
        return f"set brightness to {data.get('brightness', '')}%"
    if path == "/api/startup":
        name = str(data.get("id", "")).split(":", 1)[-1]
        return f"{'enable' if data.get('enabled') else 'disable'} startup {name}".strip()
    if path == "/api/recycle-bin/empty":
        return "empty the Recycle Bin"
    if path == "/api/files/rename":
        old = os.path.basename(str(data.get("path") or ""))
        return f"rename {old} to {data.get('name', '')}".strip()
    if path == "/api/files/delete":
        return f"delete {os.path.basename(str(data.get('path') or ''))}".strip()
    if path == "/api/files/move":
        source = os.path.basename(str(data.get("path") or "").replace("\\", "/").rstrip("/"))
        folder = os.path.basename(str(data.get("destination") or "").replace("\\", "/").rstrip("/"))
        return f"move {source} to {folder}".strip()
    if path == "/api/files/mkdir":
        return f"create folder {data.get('name', '')}".strip()
    if path == "/api/files/save":
        return f"edit {os.path.basename(str(data.get('path') or ''))}".strip()
    if path == "/api/torrents/control":
        action = str(data.get("action", "")).strip().lower()
        short = str(data.get("hash", ""))[:8]
        return f"{action} torrent {short}".strip()
    if path == "/api/shortcuts":
        op = str(data.get("op", "")).strip().lower()
        kind = str(data.get("kind", "")).strip().lower()
        name = data.get("new_name") or data.get("name") or data.get("old_name") or ""
        return f"{op} {kind} {name}".strip()
    return None


# --------------------------------------------------------------------------
# HTTP server
# --------------------------------------------------------------------------

CFG = load_config()
STATS = StatsCollector()
GPU = GpuMonitor()
DOWNLOADS = DownloadsMonitor(CFG)
TIMER = SleepTimer()
AWAKE = KeepAwake()
ACTIVITY = ActivityLog()
VOLUME = AudioBridge()
BRIGHTNESS = BrightnessBridge()
MEDIA = MediaBridge()
CAPTURE = CaptureBridge()
CLIPHIST = ClipboardHistory()


def _json_bytes(payload):
    return json.dumps(payload).encode("utf-8")


# --------------------------------------------------------------------------
# Self-update
# --------------------------------------------------------------------------


def _version_tuple(version):
    parts = []
    for piece in str(version).split("."):
        try:
            parts.append(int(piece))
        except ValueError:
            parts.append(0)
    while len(parts) < 2:
        parts.append(0)
    return tuple(parts)


def _fetch_latest_agent():
    """Downloads the agent script from GitHub and returns (text, version)."""
    req = urllib.request.Request(AGENT_UPDATE_URL, headers={"User-Agent": "PCCommanderAgent"})
    with urllib.request.urlopen(req, timeout=20) as resp:
        raw = resp.read()
    if len(raw) > 2 * 1024 * 1024:
        raise RuntimeError("the downloaded file is too large to be the agent")
    text = raw.decode("utf-8")
    if "AGENT_VERSION" not in text or "def main()" not in text:
        raise RuntimeError("the downloaded file doesn't look like the PC Commander agent")
    try:
        compile(text, "pc_commander_server.py", "exec")
    except SyntaxError as e:
        raise RuntimeError(f"the downloaded agent has a syntax error: {e}")
    match = re.search(r'^AGENT_VERSION\s*=\s*"([^"]+)"', text, re.MULTILINE)
    if not match:
        raise RuntimeError("the downloaded agent doesn't report a version")
    return text, match.group(1)


def check_agent_update():
    """Compares this agent's version with the one published on GitHub."""
    _, latest = _fetch_latest_agent()
    current = AGENT_VERSION
    return {
        "current": current,
        "latest": latest,
        "available": _version_tuple(latest) > _version_tuple(current),
        "url": AGENT_UPDATE_URL,
    }


def install_agent_update():
    """Downloads the latest agent, replaces this script and restarts the process."""
    text, latest = _fetch_latest_agent()
    current = AGENT_VERSION
    if _version_tuple(latest) <= _version_tuple(current):
        return {
            "ok": True,
            "current": current,
            "latest": latest,
            "updated": False,
            "message": f"already on version {current}",
        }
    tmp_path = AGENT_SCRIPT_PATH + ".new"
    with open(tmp_path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    os.replace(tmp_path, AGENT_SCRIPT_PATH)
    print(f"[update] installed agent {latest} (was {current})")
    threading.Timer(1.0, _restart_agent).start()
    return {
        "ok": True,
        "current": current,
        "latest": latest,
        "updated": True,
        "message": f"updated to version {latest}; restarting",
    }


def _restart_agent():
    """Exits this process and makes sure a fresh agent starts with the new script."""
    print("[update] restarting agent")
    try:
        sys.stdout.flush()
        sys.stderr.flush()
    except Exception:
        pass
    if os.environ.get("PC_COMMANDER_TRAY") == "1":
        # The tray launcher starts a new agent as soon as this process exits.
        os._exit(0)
    try:
        kwargs = {"cwd": BASE_DIR, "close_fds": True}
        if IS_WINDOWS:
            kwargs["creationflags"] = (
                getattr(subprocess, "DETACHED_PROCESS", 0)
                | getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
            )
        subprocess.Popen([sys.executable, AGENT_SCRIPT_PATH], **kwargs)
    except Exception as e:
        print(f"[update] could not start the new agent: {e}")
    os._exit(0)


class Handler(BaseHTTPRequestHandler):
    server_version = f"PCCommander/{AGENT_VERSION}"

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

    def _send_download(self, requested):
        """Streams a file (or a zip of a folder) inside the file roots,
        honoring a Range header so media players can seek while streaming."""
        real = _allowed_real_path(requested)
        if os.path.isdir(real):
            tmp, zip_name = zip_directory(real)
            try:
                self._send_download_file(tmp, zip_name)
            finally:
                try:
                    os.remove(tmp)
                except OSError:
                    pass
            return
        if not os.path.isfile(real):
            raise RuntimeError("not a file")
        self._send_download_file(real, os.path.basename(real))

    def _send_download_file(self, real, name):
        size = os.path.getsize(real)
        start, end = 0, max(size - 1, 0)
        partial = False
        header = self.headers.get("Range")
        if header and header.startswith("bytes="):
            spec = header[6:].split(",")[0].strip()
            first, _, last = spec.partition("-")
            try:
                if first == "":
                    length = int(last)
                    start = max(0, size - length)
                else:
                    start = int(first)
                    if last:
                        end = min(int(last), size - 1)
            except ValueError:
                start, end = 0, max(size - 1, 0)
            if start > end or start >= size:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            partial = True
        length = max(0, end - start + 1)
        with open(real, "rb") as f:
            self.send_response(206 if partial else 200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header(
                "Content-Disposition",
                "attachment; filename*=UTF-8''" + urllib.parse.quote(name),
            )
            if partial:
                self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            self.send_header("Content-Length", str(length))
            self.end_headers()
            f.seek(start)
            remaining = length
            while remaining > 0:
                chunk = f.read(min(64 * 1024, remaining))
                if not chunk:
                    break
                try:
                    self.wfile.write(chunk)
                except Exception:
                    return
                remaining -= len(chunk)

    def _handle_files(self):
        parsed = urllib.parse.urlparse(self.path)
        query = urllib.parse.parse_qs(parsed.query)
        requested = query.get("path", [""])[0]
        try:
            if parsed.path == "/api/files":
                self._send(200, list_directory(requested))
            elif parsed.path == "/api/files/download":
                self._send_download(requested)
            elif parsed.path == "/api/files/search":
                term = query.get("q", [""])[0]
                limit = query.get("limit", ["50"])[0]
                mode = (query.get("mode", ["name"])[0] or "name").strip().lower()
                if mode == "content":
                    self._send(200, search_file_contents(term, limit))
                else:
                    self._send(200, search_files(term, limit))
            elif parsed.path == "/api/files/preview":
                cap = query.get("max_bytes", [str(TEXT_PREVIEW_MAX_BYTES)])[0]
                self._send(200, preview_text_file(requested, cap))
            elif parsed.path == "/api/files/usage":
                self._send(200, folder_usage(requested))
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
        elif self.path.startswith("/api/screenshot"):
            parsed = urllib.parse.urlparse(self.path)
            query = urllib.parse.parse_qs(parsed.query)
            try:
                display_index = int(query.get("display", ["0"])[0])
            except ValueError:
                display_index = 0
            try:
                body, content_type = capture_screenshot(display_index)
                self._send_bytes(200, body, content_type)
            except Exception as e:
                self._send(500, {"error": str(e)})
        elif self.path == "/api/displays":
            try:
                self._send(200, {"displays": list_displays()})
            except Exception as e:
                self._send(500, {"error": str(e)})
        elif self.path == "/api/timer":
            self._send(200, TIMER.status())
        elif self.path == "/api/awake":
            self._send(200, AWAKE.status())
        elif self.path.startswith("/api/clipboard/history"):
            parsed = urllib.parse.urlparse(self.path)
            query = urllib.parse.parse_qs(parsed.query)
            self._send(200, {"items": CLIPHIST.recent(query.get("limit", ["20"])[0])})
        elif self.path == "/api/clipboard":
            try:
                text = read_clipboard()
                CLIPHIST.add(text, "fetched")
                self._send(200, {"text": text})
            except Exception as e:
                self._send(500, {"error": str(e)})
        elif self.path == "/api/volume":
            try:
                self._send(200, {"volume": VOLUME.get_volume()})
            except Exception as e:
                self._send(500, {"error": str(e)})
        elif self.path == "/api/audio/outputs":
            try:
                devices = VOLUME.list_outputs()
                active = VOLUME.default_output()
                for d in devices:
                    d["active"] = (d["id"] == active)
                self._send(200, {"devices": devices, "active": active})
            except Exception as e:
                self._send(500, {"error": str(e)})
        elif self.path == "/api/brightness":
            try:
                value = BRIGHTNESS.get_brightness()
                self._send(200, {"available": value is not None, "brightness": value})
            except Exception as e:
                self._send(500, {"error": str(e)})
        elif self.path == "/api/startup":
            try:
                self._send(200, {"items": startup_entries()})
            except Exception as e:
                self._send(500, {"error": str(e)})
        elif self.path.startswith("/api/activity"):
            parsed = urllib.parse.urlparse(self.path)
            query = urllib.parse.parse_qs(parsed.query)
            self._send(200, {
                "items": ACTIVITY.recent(query.get("limit", ["50"])[0]),
                "time": time.time(),
            })
        elif self.path == "/api/shortcuts":
            self._send(200, shortcuts_snapshot())
        elif self.path == "/api/agent/update":
            try:
                self._send(200, check_agent_update())
            except Exception as e:
                self._send(502, {"error": f"Could not check GitHub for a newer agent: {e}"})
        elif self.path == "/api/config":
            # Only what the phone needs to render the UI.
            self._send(200, {
                "apps": sorted((CFG.get("apps") or {}).keys()),
                "commands": sorted((CFG.get("commands") or {}).keys()),
                "host": socket.gethostname(),
                "mac_address": CFG.get("mac_address") or "",
                "screen": dict(zip(("width", "height"), screen_size())),
                "version": AGENT_VERSION,
                "features": AGENT_FEATURES,
            })
        else:
            self._send(404, {"error": "not found"})

    def _handle_upload(self):
        parsed = urllib.parse.urlparse(self.path)
        query = urllib.parse.parse_qs(parsed.query)
        folder = query.get("path", [""])[0]
        name = query.get("name", [""])[0]
        unique = str(query.get("unique", ["0"])[0]).lower() in ("1", "true", "yes")
        label = f"upload {os.path.basename(name)}".strip()
        try:
            try:
                length = int(self.headers.get("Content-Length") or 0)
            except ValueError:
                length = 0
            if length <= 0:
                raise RuntimeError("the upload is empty")
            if length > MAX_UPLOAD_BYTES:
                raise RuntimeError("that file is too large (max 100 MB)")
            body = self.rfile.read(length)
            result = save_upload(folder, name, body, unique=unique)
            message = f"saved {result['name']} ({result['size']} bytes)"
            ACTIVITY.record(label, True, message)
            payload = {"ok": True, "message": message}
            payload.update(result)
            self._send(200, payload)
        except PermissionError as e:
            ACTIVITY.record(label, False, str(e))
            self._send(403, {"ok": False, "error": str(e)})
        except Exception as e:
            ACTIVITY.record(label, False, str(e))
            self._send(400, {"ok": False, "error": str(e)})

    def _handle_post(self, data):
        if self.path == "/api/action":
            message = run_action(CFG, data.get("action", ""))
            return 200, {"ok": True, "message": message}
        if self.path == "/api/processes/kill":
            message = end_process(data.get("pid"), data.get("name"))
            return 200, {"ok": True, "message": message}
        if self.path == "/api/mouse":
            message = run_mouse_command(data)
            return 200, {"ok": True, "message": message}
        if self.path == "/api/keyboard":
            message = run_keyboard_command(data)
            return 200, {"ok": True, "message": message}
        if self.path == "/api/timer":
            delay = data.get("delay_seconds", 0)
            status = TIMER.schedule(data.get("action", ""), delay)
            return 200, {
                "ok": True,
                "message": f"{status['action']} in {_describe_delay(delay)}",
                "timer": status,
            }
        if self.path == "/api/timer/cancel":
            status = TIMER.cancel()
            return 200, {"ok": True, "message": "timer cancelled", "timer": status}
        if self.path == "/api/awake":
            if "on" not in data:
                raise RuntimeError("'on' is required")
            on = bool(data.get("on"))
            status = AWAKE.set(on)
            message = "keeping the PC awake" if on else "the PC can sleep again"
            return 200, {"ok": True, "message": message, "awake": status}
        if self.path == "/api/clipboard":
            if "text" not in data:
                raise RuntimeError("'text' is required")
            message = write_clipboard(data.get("text"))
            CLIPHIST.add(data.get("text"), "sent")
            return 200, {"ok": True, "message": message}
        if self.path == "/api/volume":
            if "volume" not in data:
                raise RuntimeError("'volume' is required")
            percent = VOLUME.set_volume(data.get("volume"))
            return 200, {"ok": True, "message": f"volume set to {percent}%", "volume": percent}
        if self.path == "/api/audio/outputs":
            device_id = str(data.get("id") or "").strip()
            if not device_id:
                raise RuntimeError("'id' is required")
            devices = VOLUME.list_outputs()
            if len(devices) <= 1:
                raise RuntimeError("this PC has no other playback device to switch to")
            match = None
            for d in devices:
                if d["id"] == device_id:
                    match = d
                    break
            if match is None:
                raise RuntimeError("that playback device was not found")
            VOLUME.set_output(device_id)
            name = match.get("name") or "the chosen device"
            return 200, {"ok": True, "message": f"switched output to {name}", "active": device_id}
        if self.path == "/api/brightness":
            if "brightness" not in data:
                raise RuntimeError("'brightness' is required")
            percent = BRIGHTNESS.set_brightness(data.get("brightness"))
            return 200, {"ok": True, "message": f"brightness set to {percent}%", "brightness": percent}
        if self.path == "/api/startup":
            if "id" not in data or "enabled" not in data:
                raise RuntimeError("'id' and 'enabled' are required")
            enabled = set_startup_enabled(data.get("id"), data.get("enabled"))
            name = str(data.get("id")).split(":", 1)[-1]
            word = "enabled" if enabled else "disabled"
            return 200, {"ok": True, "message": f"{word} {name}", "enabled": enabled}
        if self.path == "/api/recycle-bin/empty":
            count, size = empty_recycle_bin()
            if count <= 0:
                return 200, {
                    "ok": True,
                    "message": "the Recycle Bin is already empty",
                    "count": 0,
                    "size": 0,
                }
            unit = "item" if count == 1 else "items"
            return 200, {
                "ok": True,
                "message": f"removed {count} {unit} from the Recycle Bin",
                "count": count,
                "size": size,
            }
        if self.path == "/api/files/rename":
            result = rename_entry(data.get("path", ""), data.get("name", ""))
            payload = {"ok": True, "message": f"renamed to {result['name']}"}
            payload.update(result)
            return 200, payload
        if self.path == "/api/files/delete":
            result = delete_entry(data.get("path", ""))
            payload = {"ok": True, "message": f"deleted {result['name']}"}
            payload.update(result)
            return 200, payload
        if self.path == "/api/files/move":
            result = move_entry(data.get("path", ""), data.get("destination", ""))
            payload = {"ok": True, "message": f"moved {result['name']}"}
            payload.update(result)
            return 200, payload
        if self.path == "/api/files/mkdir":
            result = create_folder(data.get("path", ""), data.get("name", ""))
            payload = {"ok": True, "message": f"created folder {result['name']}"}
            payload.update(result)
            return 200, payload
        if self.path == "/api/files/save":
            result = write_text_file(data.get("path", ""), data.get("text", None))
            payload = {
                "ok": True,
                "message": f"saved {result['name']} (backup kept as {result['backup']})",
            }
            payload.update(result)
            return 200, payload
        if self.path == "/api/torrents/control":
            action = str(data.get("action", "")).strip().lower()
            message = DOWNLOADS.control_torrent(data.get("hash", ""), action)
            return 200, {"ok": True, "message": message}
        if self.path == "/api/shortcuts":
            message = update_shortcut(data)
            payload = {"ok": True, "message": message}
            payload.update(shortcuts_snapshot())
            return 200, payload
        if self.path == "/api/agent/update":
            try:
                return 200, install_agent_update()
            except Exception as e:
                raise RuntimeError(f"Could not update the agent from GitHub: {e}")
        return 404, {"error": "not found"}

    def do_POST(self):
        if not self._authorized():
            self._send(401, {"error": "unauthorized"})
            return
        if self.path.startswith("/api/files/upload"):
            self._handle_upload()
            return
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b"{}"
        label = None
        try:
            data = json.loads(raw.decode("utf-8") or "{}")
            if not isinstance(data, dict):
                raise RuntimeError("expected a JSON object")
            label = _activity_label(self.path, data)
            code, payload = self._handle_post(data)
        except Exception as e:
            code, payload = 400, {"ok": False, "error": str(e)}
        if label:
            ACTIVITY.record(label, code < 300,
                            payload.get("error") or payload.get("message"))
        self._send(code, payload)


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
    # After a self-update the old process may still hold the port for a moment.
    deadline = time.time() + 10
    while True:
        try:
            server = ThreadingHTTPServer(("0.0.0.0", port), Handler)
            break
        except OSError:
            if time.time() >= deadline:
                raise
            time.sleep(0.5)
    host = socket.gethostname()
    token = CFG.get("token", "")
    print()
    print(f"----- {time.strftime('%Y-%m-%d %H:%M:%S')} -----")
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
