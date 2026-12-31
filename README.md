# PC Commander

Monitor and control a Windows 11 PC from an iPhone.

A Python agent runs on the PC and exposes live stats, active downloads, and a small
set of whitelisted actions over HTTP. A native SwiftUI app on the iPhone talks to it
over Tailscale (or home Wi-Fi). Both live in this repository:

| Path | What it is |
|---|---|
| `server/pc_commander_server.py` | The agent that runs on the PC. Python 3, standard library only (`psutil` optional). |
| `server/setup.ps1` | One-shot Windows installer that downloads, installs Python if needed, and starts the agent. |
| `server/start_agent.bat` | Restarts the agent afterwards. |
| `PC Commander/` | The SwiftUI iOS app (iOS 26). |
| `.github/workflows/build-ipa.yml` | GitHub Actions workflow that builds an unsigned `.ipa`. |
| `server/config.json` | Created on the PC at first run; holds the port, pairing token and whitelists. Not in git. |

---

## 1. Set up the PC

On the PC, click **Start**, type `PowerShell`, press **Enter**, and paste:

```powershell
irm https://raw.githubusercontent.com/Frosty9999/pc-commander/main/server/setup.ps1 | iex
```

The script:

1. Stops any agent already running from `%USERPROFILE%\PCCommander` and its tray, so an update replaces the old one instead of colliding on the port.
2. Finds Python (`python` or `py`), and installs Python 3.12 with `winget` if it is missing.
3. Downloads the latest `pc_commander_server.py`, `start_agent.bat` and `pc_commander_tray.ps1` into `%USERPROFILE%\PCCommander`.
4. Installs `psutil` if pip is available (enables network rate, battery, faster CPU sampling).
5. Registers a logon scheduled task (**PC Commander Agent**) that starts the agent hidden at every login — falling back to the per-user `Run` registry key if Task Scheduler needs elevation.
6. Starts the agent now, hidden under **pythonw**, with a tray icon in the notification area.

**To update the PC agent later, run the same one-line command again.** The app's newer
features need the newer agent; until it is updated their endpoints answer 404 and the app
says the agent is an older version. `config.json` (token, settings) is left untouched.

The agent has no console window. Its output — addresses, the **pairing token**, errors —
goes to `%USERPROFILE%\PCCommander\agent.log`, and the setup command prints the end of
that log. The tray icon (under the hidden icons arrow) offers **Open logs** (opens
`agent.log` in Notepad) and **Quit**, which stops the agent. `start_agent.bat` still starts
the agent in a visible console window if you want to watch it live.

On first run the agent writes `config.json` next to itself with a random token.

## 2. Reach the PC from anywhere (Tailscale)

Install Tailscale on the PC and on the iPhone and sign in to both with the same
account. The PC gets a `100.x.x.x` address that works from anywhere, and traffic is
encrypted device to device — no router ports, no domain. The app's address field accepts
`100.64.0.5:8765`, `http://100.64.0.5:8765`, or a bare host (port 8765 is assumed).
An `https://` address without a port uses 443.

On home Wi-Fi the PC's `192.168.x.x` address works too, without Tailscale. That path is
plain HTTP on the local network, so use Tailscale if the network is shared.

### If the phone can't run a VPN (e.g. the Spark Driver app)

The Spark Driver app flags an active VPN tunnel on the phone. Tailscale is a tunnel, so
the phone-side VPN is what triggers it — not the PC side. Options:

- **Tailscale Funnel** on the PC only: `tailscale funnel --bg 8765`, giving an
  `https://<host>.<tailnet>.ts.net` URL with no phone VPN. The first run prints a link to
  enable Funnel for the tailnet. Enter the URL in the app as is. App builds from before
  the https-port fix need `:443` on the end. `--bg` keeps Funnel on across reboots;
  `tailscale funnel --https=443 off` turns it off. The host name becomes public in
  certificate logs.
- **Cloudflare Tunnel**: `cloudflared tunnel` on the PC pointing at
  `http://127.0.0.1:8765`, optionally behind Cloudflare Access. No phone VPN.
- Or simply turn Tailscale off while dashing.

Both tunnels put the action endpoints on the public internet behind the pairing token
alone — keep the generated token long, and prefer Access if you use Cloudflare. And
avoid trying to hide the VPN interface from the driver app: the terms prohibit VPN use
while dashing, and an account can be deactivated regardless.

## 3. Connect the iPhone app

Open the app, enter the address (e.g. `100.64.0.5:8765`) and the token from the agent
window, tap **Connect**. Settings → Edit changes the address or token later.

The agent speaks plain http. An `https://` address is meant for a tunnel hostname such as
`https://pc.example.ts.net`; if one is typed on a raw IP address the app treats it as
`http://<ip>:8765`, and a TLS failure over a hostname shows a message saying the agent is
plain http or that Tailscale Funnel is not running.

## 4. Install the app on the iPhone (sideload)

The app is installed as an unsigned `.ipa` and re-signed on your PC with a free Apple ID:

1. Push to `main` (or run **Actions → Build IPA → Run workflow**) on
   [the repository](https://github.com/Frosty9999/pc-commander/actions).
2. Wait for the run to finish, open it and download the **`PCCommander-ipa`** artifact.
3. Install with **AltStore** or **Sideloadly** on the PC, signed in with your Apple ID.

Free-account signatures expire after 7 days; AltStore re-signs over Wi-Fi when the phone
and PC are on the same network, and you get 3 apps / 10 App IDs at a time.

The workflow (`build-ipa.yml`) archives the app unsigned for `generic/platform=iOS` with
the latest stable Xcode, wraps the `.app` in a `Payload/` folder, zips it into
`PCCommander.ipa`, and uploads it as a 30-day artifact.

---

## What the app does

| Tab | Content |
|---|---|
| **Home** | Online status and host name; CPU % with 60-sample sparkline; memory % with sparkline and used/total; a GPU card with load and VRAM when the PC has an NVIDIA GPU (absent otherwise); storage per disk; network download/upload rates; uptime and battery. Polls every 1.5 s while reachable, backs off to 4 s when offline. Pull to refresh. Up to four pinned Controls actions can be shown at the top, including a Live screen button that opens the live remote (pin, reorder or unpin them from the pin button in the toolbar; kept on the phone, and pins for apps or commands removed from the PC are dropped). When the PC is offline it shows a **Wake PC** button (Wake-on-LAN magic packet) and a setup guide for enabling WoL in Windows. The folder button in the top-right opens the **Files** browser: list folders under the configured roots, open subfolders, preview images, text files, PDFs (page by page) and play audio and video files (streaming player with play/pause and a scrubber) in the app, save files to the phone, upload a photo or file from the phone into the folder being viewed (the Upload menu also has **Scan document** for a multi-page scan saved as a PDF without overwriting existing files, and **New folder** for creating a folder there), rename, delete or move an item (long-press a row; Move opens a folder picker, and a folder also offers Download as zip; the sort menu in the toolbar orders a folder or the search results by name, date modified or size, ascending or descending, folders always first, and the choice is remembered), search for files and folders by name across the roots, and open the **Disk usage** screen for the folder being viewed. The clock button opens the **Activity** log: recent actions taken from the phone with their time and whether they succeeded. While keep-awake is active, an **Awake** badge shows next to the host. |
| **Downloads** | A summary card at the top: bytes downloaded today, how many files finished today, the current combined download rate and a small sparkline of the speed sampled on each poll. Active transfers: files still growing in watched folders (`.crdownload`, `.part`, `.tmp`, `.download`, or modified in the last 3 minutes, with speed from size deltas) and qBittorrent torrents (progress bar, size, speed, ETA). Each torrent row has a **Pause** or **Resume** button that acts on its hash and refreshes the list to show the new state. Below them, **Recently downloaded** lists files finished in the watched folders in the last 24 hours, newest first (up to 20), with size and how long ago, so the tab shows something even when nothing is transferring. |
| **Processes** | Top processes by memory and CPU (up to 15 of each, merged), sorted by memory or CPU, refreshed every 2.5 s. Each row has an **End** button that asks for confirmation before terminating that PID. |
| **Controls** | A slim list of collapsible cards: each card starts collapsed to a single header row (icon, name, chevron and any live value such as volume % or an Active badge) and expands or collapses when tapped, with the expanded set saved on the phone. Inside: media and volume keys (play/pause, prev, next, volume −/+, mute), with the current track's title and artist shown above them when the PC is playing something; a **Volume** card with a 0–100 % slider for the PC's master output that starts at the PC's current level, plus a playback device menu to switch the default output (or a note when there is only one device), and a **Brightness** card with a 0–100 % slider for the built-in display (or a note when the PC has no adjustable display); lock, sleep, restart and shut down (restart/shutdown ask for confirmation); **Empty Recycle Bin** (confirm first, then reports how many items were removed or that the bin was already empty); **Sleep timer** (sleep or shut down after 15 min, 30 min, 1 hour or 2 hours, with a live countdown and Cancel); **Keep awake** (a toggle that stops the PC from sleeping until it is switched off or the agent stops); **Touchpad** (drag to move the cursor, tap to left-click, two-finger tap to right-click, two-finger drag to scroll, plus explicit Left/Right click buttons); **Keyboard** (a text field to type on the PC plus a key bar with Enter, Esc, Tab, Backspace, arrows and Ctrl+C/V/A); **Clipboard** (send text from the phone to the PC's clipboard, fetch what is on the PC's clipboard to copy on the phone, and a **Recent** list of the last clipboard texts the agent remembers, each with Copy and To PC buttons); **Capture screenshot** to view the PC's display in the app, and **Live screen** as a full remote control for the desktop: it streams frames several times a second, a tap clicks at that spot, holding or a two-finger tap right-clicks, one-finger drag moves the cursor, two-finger drag scrolls the wheel (or pans the view when zoomed), a pinch zooms up to 4× around the pinch point, a dot shows where the PC's cursor is, and the key strip lives in a bottom drawer: collapsed to a small grab handle so the picture keeps its space, pulled up (or tapped, or toggled from the toolbar keyboard button) to type text and send Esc/Tab/Backspace/Enter/arrows with Ctrl/Alt/Shift/Win modifiers, dropped down again to hide it — when the PC has more than one monitor, a Display picker above the buttons chooses which display both capture, and pointer taps land on that display — both views have a **Save to Photos** toolbar button (add-only Photos permission on first use); launch buttons for whitelisted apps; buttons for whitelisted commands. |
| **Settings** | Address (editable), masked token with copy button, connection status, an **Agent** card showing the installed version and features with a **Latest on GitHub** check and an **Update agent** button (asks first, then the PC downloads the new agent and restarts it), an **Accent color** picker (Cyan, Blue, Violet, Pink, Orange, Green — applied immediately and remembered), **Launch buttons** manager (add, rename and remove whitelisted apps and commands; saved to the PC's `config.json`), a **Startup apps** screen listing what Windows starts at login with Disable/Enable buttons, instructions to run the agent, and the PC's allowed apps and commands. |

First-run screen is a connect form explaining the agent and Tailscale.

While a download is active, the app shows a **Live Activity** on the Lock Screen and
Dynamic Island: the current file's name, its speed, and progress when known. It is
started and updated by the app's polling whenever the fastest download changes, and ends
when nothing is downloading or the app disconnects. The app keeps polling for the extra
background time iOS grants after it is sent to the background so the activity stays
current while connected.

A home screen widget (small and medium) shows the paired PC's CPU %, memory usage and
an Online/Offline badge. The app writes the latest snapshot and connection details into
the shared App Group, the widget refreshes its timeline every 15 minutes by calling
`/api/status` directly, and the app reloads the widget whenever connectivity changes.

Two Control Center controls work without opening the app: **Lock PC** (a button that sends
the `lock` action) and **Keep Awake** (a toggle backed by `/api/awake`). Both read the
pairing from the shared App Group, the toggle falls back to the last known state when the
PC is unreachable, and a failed action shows a message saying the PC cannot be reached.

## Agent HTTP API

All endpoints except `/api/ping` require the header `X-PC-Token: <token>`
(checked with a constant-time compare).

| Method | Path | Returns |
|---|---|---|
| GET | `/api/ping` | `{ ok, host }` — reachability check, no auth |
| GET | `/api/status` | Current snapshot: `host`, `os`, `uptime`, `cpu`, `cores`, `memory_used`, `memory_total`, `memory_percent`, `disks[]`, `network{rx_rate,tx_rate}`, `battery{percent,plugged}`, `gpu{name,percent,memory_used,memory_total}` (null without an NVIDIA GPU), `cursor{x,y}` (current cursor pixel or null), `now_playing{title,artist}` (null when nothing is playing), `time` |
| GET | `/api/downloads` | `{ items: [...], recent: [...], today_bytes, today_files, time }` — `items` holds only active transfers: disk items have `name`, `size`, `rate`, `modified`, `source: "disk"`; torrents add `done`, `progress`, `eta`, `state`, `source: "qbittorrent"`; `recent` lists files finished in the watched folders in the last 24 hours (up to 20, newest first) with `size`, `modified`, `source: "recent"`; `today_bytes` and `today_files` cover files finished in the watched folders since local midnight on the PC |
| GET | `/api/config` | `{ apps: [names], commands: [names], host, mac_address, screen{width,height}, version, features[] }` — `version` is the agent version (currently `1.3`) and `features` lists what it supports; both absent on older agents |
| GET | `/api/agent/update` | Downloads `pc_commander_server.py` from the project's GitHub and compares versions → `{ current, latest, available, url }`; 502 with `error` when GitHub cannot be reached |
| POST | `/api/agent/update` | Downloads the latest agent, validates it, replaces its own script, restarts itself and replies first → `{ ok, current, latest, updated, message }`; `updated` is false when already on the latest version |
| GET | `/api/processes` | `{ processes: [{ pid, name, memory, cpu }], time }` — top 15 by memory merged with top 15 by CPU |
| GET | `/api/screenshot?display=` | JPEG image of the chosen display (`display` is the 0-based index from `/api/displays`; default 0 = primary) (not JSON) |
| GET | `/api/displays` | `{ displays: [{ index, name, x, y, width, height, primary }] }` — the PC's monitors with their virtual-desktop rectangles, primary first |
| GET | `/api/files?path=` | `{ path, parent, roots, entries: [{ name, path, is_dir, size, modified }] }` — lists a folder inside `file_roots`; empty `path` = the default root. 403 when outside the roots |
| GET | `/api/files/download?path=` | Raw bytes of a file inside `file_roots` with `Content-Disposition: attachment`. A folder path instead returns a zip of that folder, built into a temp file and deleted after sending. Streams in 64 KB chunks and honors a `Range` header (206 with `Content-Range`), so the in-app media player can stream and seek |
| GET | `/api/files/usage?path=` | `{ path, name, total, entries: [{ name, path, is_dir, size }], truncated }` — the biggest entries directly inside a folder under `file_roots` (top 25, sorted largest first; walks capped at 8 levels and 10 seconds, with `truncated: true` when cut short) |
| GET | `/api/files/preview?path=&max_bytes=` | `{ name, size, truncated, text }` — the start of a text file (default and max 256 KB; `truncated` when the file is longer; 400 when the file looks binary) |
| POST | `/api/torrents/control` | Body `{ "hash": "<torrent hash>", "action": "pause" \| "resume" }` → pauses or resumes that one torrent through the qBittorrent WebUI API (tries both the `pause`/`resume` and 5.x `stop`/`start` endpoints) → `{ ok, message }` |
| GET | `/api/files/search?q=&limit=&mode=` | `{ query, items: [{ name, path, folder, is_dir, size, modified }], truncated }` — with `mode=name` (default) files and folders whose name contains `q`; with `mode=content` text files whose contents contain `q`, each item adding `line` and `snippet`. Walks under `file_roots` (default 50 results, max 200; name search stops after 60,000 entries or 10 s; content search caps 512 KB per file, 8 MB total and 15 s; `truncated: true` when cut short) |
| POST | `/api/files/upload?path=&name=` | Raw body bytes (not JSON) are written as `name` into the folder `path` inside `file_roots`; replaces a file of the same name, max 100 MB; with `unique=1` an existing file is never replaced — "Name (2).ext" is chosen instead → `{ ok, message, name, path, size }` |
| POST | `/api/files/rename` | Body `{ "path": "...", "name": "new name" }` → renames a file or folder inside `file_roots` (refuses an existing name and the roots themselves) → `{ ok, message, name, path }` |
| POST | `/api/files/delete` | Body `{ "path": "..." }` → removes a file, or a folder and everything in it, inside `file_roots` (refuses the roots themselves) → `{ ok, message, name, path, is_dir }` |
| POST | `/api/files/move` | Body `{ "path": "...", "destination": "<folder path>" }` → moves a file or folder into another folder inside `file_roots` (refuses an existing name, the roots themselves, moving into the same folder, and moving a folder inside itself) → `{ ok, message, name, path, folder }` |
| POST | `/api/files/mkdir` | Body `{ "path": "<folder>", "name": "..." }` → creates a new folder inside `file_roots` (refuses an existing name) → `{ ok, message, name, path, folder }` |
| POST | `/api/files/save` | Body `{ "path": "<file>", "text": "..." }` → overwrites a text file inside `file_roots` (max 512 KB, must not be binary), keeping the old contents as `<name>.bak` → `{ ok, message, name, size, backup }` |
| GET | `/api/timer` | `{ active, action, remaining, total, ends_at }` — current sleep timer state and seconds left |
| POST | `/api/timer` | Body `{ "action": "sleep" \| "shutdown", "delay_seconds": 900 }` → `{ ok, message, timer }`; schedules the action (1 s–24 h) |
| POST | `/api/timer/cancel` | Cancels the timer → `{ ok, message, timer }` |
| GET | `/api/awake` | `{ active, since }` — whether keep-awake is holding the PC out of sleep |
| POST | `/api/awake` | Body `{ "on": true \| false }` → `{ ok, message, awake }`; keeps the PC awake via `SetThreadExecutionState` until switched off or the agent stops |
| GET | `/api/clipboard` | `{ text }` — the text currently on the PC's clipboard (empty string when it holds no text) |
| POST | `/api/clipboard` | Body `{ "text": "..." }` → `{ ok, message }`; puts text onto the PC's clipboard (max 100,000 characters) |
| GET | `/api/clipboard/history?limit=` | `{ items: [{ id, text, time, source }] }` — recent clipboard texts remembered by the agent (last 20, newest first, duplicates moved to the top; `source` is `"sent"` or `"fetched"`) |
| GET | `/api/volume` | `{ volume }` — the PC's master output volume, 0–100 (Windows CoreAudio, via a kept-alive helper) |
| POST | `/api/volume` | Body `{ "volume": 0–100 }` → `{ ok, message, volume }`; sets the master output volume |
| GET | `/api/audio/outputs` | `{ devices: [{ id, name, active }], active }` — active playback devices from Windows CoreAudio, with the current default marked |
| POST | `/api/audio/outputs` | Body `{ "id": "<device id>" }` → `{ ok, message, active }`; switches the default playback device (400 when there is no other device or the id is unknown) |
| GET | `/api/brightness` | `{ available, brightness }` — the built-in display's brightness, 0–100; `available: false` when the PC has no adjustable display (e.g. a desktop monitor) |
| POST | `/api/brightness` | Body `{ "brightness": 0–100 }` → `{ ok, message, brightness }`; sets the brightness (400 with a message when no adjustable display exists) |
| GET | `/api/startup` | `{ items: [{ id, name, command, location, source, enabled }] }` — Windows startup entries from the HKCU/HKLM Run keys (including WOW6432Node) and the Startup folders, with their StartupApproved state |
| POST | `/api/startup` | Body `{ "id": "...", "enabled": true \| false }` → `{ ok, message, enabled }`; sets the StartupApproved flag for that entry (machine-wide entries need the agent running as administrator) |
| POST | `/api/recycle-bin/empty` | Empties the Windows Recycle Bin via the shell API → `{ ok, message, count, size }`; `count` is 0 with "already empty" when there was nothing to remove |
| GET | `/api/shortcuts` | `{ apps: [{ name, target }], commands: [{ name, target }] }` — whitelisted launch buttons with their paths/lines |
| GET | `/api/activity?limit=` | `{ items: [{ id, time, action, ok, detail }], time }` — recent actions taken from the phone, newest first (in memory, last 100; `limit` default 50, max 100) |
| POST | `/api/shortcuts` | Body `{ "op": "add", "kind": "app" \| "command", "name": "...", "target": "..." }`, `{ "op": "rename", "kind": "...", "old_name": "...", "new_name": "..." }` or `{ "op": "remove", "kind": "...", "name": "..." }` → `{ ok, message, apps, commands }`; saved to `config.json` |
| POST | `/api/action` | Body `{ "action": "..." }` → `{ ok, message }` or `{ ok: false, error }` (HTTP 400) |
| POST | `/api/processes/kill` | Body `{ "pid": 1234, "name": "chrome.exe" }` → ends that one process. The name must still match the PID, and the agent refuses to end itself |
| POST | `/api/mouse` | Body `{ "command": "move", "dx": 12, "dy": -4 }`, `{ "command": "click", "button": "left" \| "right" }`, `{ "command": "scroll", "dy": 3 }` (wheel notches, positive = up) or `{ "command": "move_to", "x": 800, "y": 450, "click": true, "button": "left" }` (absolute screen pixels; `click` defaults to true) → moves the cursor, clicks or scrolls on Windows |
| POST | `/api/keyboard` | Body `{ "command": "text", "text": "hello" }` types Unicode text into the focused window (max 2000 chars; newline = Enter, tab = Tab), or `{ "command": "key", "key": "c", "modifiers": ["ctrl"] }` presses a key / shortcut. Keys: enter, esc, tab, backspace, delete, up, down, left, right, home, end, space, or a letter/digit. Modifiers: ctrl, alt, shift, win |

Actions: `play_pause`, `next`, `previous`, `stop`, `volume_up`, `volume_down`, `mute`,
`lock`, `sleep`, `shutdown`, `restart`, `cancel_power`, `launch:<app name>`,
`command:<command name>`. Anything else is rejected.

## Configuration (`server/config.json`)

| Key | Purpose |
|---|---|
| `port` | HTTP port, default `8765` |
| `token` | Pairing token, generated on first run |
| `download_dirs` | Folders scanned for active downloads and recently finished files (default: the user's Downloads folder) |
| `qbittorrent` | Optional `{ "url", "username", "password" }` for the qBittorrent WebUI (API v2) |
| `mac_address` | The PC adapter's MAC address (e.g. `AA:BB:CC:DD:EE:FF`), used by the app to send a Wake-on-LAN packet when the PC is asleep or off |
| `file_roots` | Folders the Files browser and file download may read from (default: `[home folder]`); paths outside these are refused |
| `apps` | `{ "Display name": "C:\\path\\to\\app.exe" }` shown as launch buttons |
| `commands` | `{ "Display name": "command line" }` shown as command buttons; nothing else can run |

`config.json` is gitignored so the pairing token never reaches GitHub.

---

## Security notes

- The pairing token is the only gate on the agent. It is compared in constant time and
  the agent refuses every endpoint without it (except `/api/ping`).
- Traffic is plain HTTP. Over Tailscale it is encrypted in the tunnel; on an open LAN it
  is not. Prefer Tailscale away from trusted home Wi-Fi.
- The PC's action surface is a strict whitelist: only the apps and commands in
  `config.json` can be launched, and only the listed system actions exist.
- The app stores the address and token in UserDefaults for simplicity; both can be
  cleared with **Forget this PC** in Settings.

## Work done so far

1. Chosen architecture: a Python agent on the PC + a native SwiftUI client, reached over
   Tailscale, with the app sideloaded as an unsigned `.ipa`.
2. Built the agent (stats via Windows APIs with `psutil` as an optional upgrade;
   downloads monitor with growth rate and qBittorrent; allowlisted actions; token auth).
3. Built the iOS app: connect flow, four tabs, dark theme, live polling with history
   sparklines, and an app icon.
4. Verified the app builds for the simulator.
5. Added the one-line Windows setup script (`setup.ps1`), the launcher batch file, and
   published the repo to GitHub (`Frosty9999/pc-commander`).
6. Added the GitHub Actions workflow that builds an unsigned `PCCommander.ipa` artifact.
7. Added Wake-on-LAN: the agent config holds `mac_address`, the app caches it and sends a
   magic packet over UDP broadcast from the Home tab when the PC is offline.
8. Added the Processes tab: the agent lists top processes by memory and CPU, and the app
   can end one single process after a confirmation.
9. Added a live download Live Activity: a widget extension renders the current download
   in the Dynamic Island and on the Lock Screen, fed by the app's polling.
10. Added PC screenshots: `GET /api/screenshot` captures the primary display on the PC,
    and Controls has a Capture screenshot button that shows it in the app.
11. Added a home screen widget: small and medium layouts with CPU, memory and
    Online/Offline status, fed by `/api/status` on a 15-minute timeline and the app's
    cached snapshot in the shared App Group.
12. Added the Touchpad: a Controls panel that sends relative cursor movement, clicks and
    two-finger scroll to a new `/api/mouse` endpoint on the agent.
13. Added keyboard control: a text field and key bar in Controls that type text and
    press keys/shortcuts through a new `/api/keyboard` endpoint (Windows `SendInput`).
14. Added the Files browser: `/api/files` and `/api/files/download` restricted to
    `file_roots`, with a Folder view in the app for opening subfolders, previewing
    images and saving files to the phone.
15. Added the sleep timer: the agent schedules sleep or shutdown after a delay and
    reports the remaining time; Controls shows a live countdown and a Cancel button.
16. Added launch-button management: Settings can add, rename and remove whitelisted apps
    and commands through `/api/shortcuts`, which the agent writes to `config.json`;
    Controls updates right away.
17. Added the activity log: the agent records every POST action taken from the phone
    (action name, time, success) in a bounded in-memory list — repeated identical actions
    within 3 s collapse into one row — exposed at `GET /api/activity`, and the app shows
    the list in an Activity screen opened from the Home toolbar, refreshed every 2 s.
18. Added the live screen view: Controls opens a screen that fetches a fresh
    `/api/screenshot` frame every second while it is open (and stops when closed), so the
    desktop can be watched as it changes without capturing by hand.
19. Added uploads: `POST /api/files/upload` writes the request body as a file into a
    folder inside `file_roots` (atomic replace, name validated, 100 MB cap), and the Files
    browser has an Upload button offering the photo library or the file picker; the folder
    reloads after the upload so the new file appears right away.
20. Added keep-awake: `GET`/`POST /api/awake` holds the PC out of sleep with
    `SetThreadExecutionState` on a dedicated thread while the toggle is on (released when
    switched off or the agent exits); Controls has the toggle and Home shows an Awake badge.
21. Added clipboard sync: `GET`/`POST /api/clipboard` reads and writes the Windows
    clipboard through the Win32 clipboard API; Controls has a card to send text to the PC
    and to fetch what is on the PC's clipboard, with a Copy button for the phone.
22. Added pointer control from the live screen: `/api/mouse` takes a `move_to` command
    that moves the cursor to absolute screen pixels and optionally clicks, `/api/config`
    reports the screen size, and the live view maps a tap to a click at that spot and a
    drag to cursor movement across the screen.
23. Added file search: `GET /api/files/search` walks `file_roots` for names containing the
    query (result cap 200, entry and time caps), and the Files sheet has a search bar that
    lists matches with their folder — a folder opens in place, a file opens or previews,
    and a folder button opens the containing folder.
24. Added rename and delete: `POST /api/files/rename` and `/api/files/delete` act inside
    `file_roots` (roots themselves are protected, existing names refused), and a long-press
    on a Files row offers Rename (with a name prompt) and Delete (with a confirmation that
    the item is removed from the PC).
25. Added Control Center controls in the widget extension: a Lock PC button and a Keep
    Awake toggle that use the pairing saved in the shared App Group, with a Control Center
    message when the PC cannot be reached; the app mirrors keep-awake state into the group
    and reloads the toggle when it changes.
26. Added torrent control: `POST /api/torrents/control` pauses or resumes one qBittorrent
    torrent by hash (supporting the 4.x and 5.x endpoints); the Downloads list also
    includes paused and unfinished torrents so a paused row stays and can be resumed, with
    Pause/Resume buttons on each torrent row.
27. Added in-app previews for text files and PDFs: `GET /api/files/preview` returns the
    first 256 KB of a text file with a truncation flag, and the Files browser shows text in
    a monospaced selectable viewer and PDFs in a paged PDFKit viewer with a page indicator,
    falling back to the share sheet for other file types.
28. Added the volume slider: `GET`/`POST /api/volume` read and set the Windows master
    volume through CoreAudio (a single persistent PowerShell helper hosts the interop),
    and Controls has a percentage slider that loads the PC's current level and sends
    updates while dragging, throttled to avoid flooding the agent.
29. Added the brightness slider: `GET`/`POST /api/brightness` read and set the built-in
    display's brightness through WMI (`WmiMonitorBrightness`), sharing the persistent
    PowerShell helper; Controls shows a percentage slider, or a note when the PC has no
    adjustable display, and sends throttled updates while dragging.
30. Added clipboard history: the agent remembers the last 20 clipboard texts it sent or
    fetched (deduplicated, newest first) at `GET /api/clipboard/history`, and the
    Clipboard card lists them with Copy and To PC buttons.
31. Added startup apps management: `GET /api/startup` lists Windows login entries from the
    Run keys and Startup folders, `POST /api/startup` toggles one through the
    StartupApproved registry values, and Settings opens a Startup apps screen with
    Disable/Enable buttons and each program's status.
32. Added the in-app media player: audio and video files from the Files browser stream from
    `/api/files/download` (now chunked with HTTP Range support) into an AVPlayer built on
    the authenticated connection, with play/pause, a scrubber and elapsed/total times.
33. Added the accent color choice: Settings shows six color swatches, and the chosen accent
    is applied everywhere through the theme's accent (buttons, sliders, highlights, chart
    lines, tab tint) and saved in UserDefaults so it survives relaunches.
34. Added Empty Recycle Bin: `POST /api/recycle-bin/empty` reads the bin with
    `SHQueryRecycleBin` and empties it with `SHEmptyRecycleBin` (no confirmation, progress
    UI or sound), reporting how many items were removed; Controls has the button behind a
    confirmation alert.
35. Added multi-display capture: `GET /api/displays` enumerates monitors with their
    rectangles, `/api/screenshot?display=` captures the chosen one, pointer `move_to`
    maps across the virtual desktop (with `MOUSEEVENTF_VIRTUALDESK`), and the Display card
    shows a picker when there is more than one monitor.
36. Added moving items: `POST /api/files/move` moves a file or folder into another folder
    inside `file_roots` (rename, falling back to `shutil.move` across drives), and the
    Files browser's long-press menu offers Move with a folder-picker sheet.
37. Added folder creation: `POST /api/files/mkdir` creates a folder inside `file_roots`,
    and the Files browser's Upload menu has a New folder action that prompts for a name
    and reloads the listing.
38. Added GPU stats: the agent reads `nvidia-smi` (cached for two seconds, and disabled
    after the first "not found") and puts `gpu` in `/api/status`; Home shows a compact GPU
    card with load and VRAM when it is present.
39. Handled stale agents: a 404 from the PC now reads as "the agent is an older version,
    re-run the setup script", and `setup.ps1` stops any running agent before downloading
    and starting the new one so an update actually takes effect.
40. Added background running: `setup.ps1` registers a logon scheduled task (per-user Run
    key fallback), starts the agent hidden under `pythonw` through `pc_commander_tray.ps1`
    with a tray icon (Open logs, Quit), the agent writes its banner to `agent.log` when it
    has no console, and the same setup command stops both agent and tray before updating.
41. Added Save to Photos: the screenshot and live screen views have a toolbar button that
    adds the image to the iPhone's photo library (asking for add-only permission the first
    time), confirming with a green checkmark or an alert with the reason.
42. Added folder zips: `/api/files/download` on a folder zips it into a temp file (deleted
    after the send) and streams it with the folder's name; the Files browser's long-press
    menu on a folder offers Download as zip, which opens the share sheet to save it to Files.
43. Added audio output switching: the audio helper enumerates CoreAudio playback devices
    and switches the default endpoint (all roles), exposed at `GET`/`POST /api/audio/outputs`,
    and the Volume card shows a menu of devices with the active one ticked.
44. Added now-playing: a media helper reads the current Windows media session's title and
    artist through GSMTC and includes `now_playing` in `/api/status`; Controls shows the
    track (and artist) above the media keys, absent when nothing is playing.
45. Added a Disk usage screen: `GET /api/files/usage` walks a folder with depth (8) and
    time (10 s) caps and returns the biggest entries; the Files browser has a Disk usage
    button that opens a sheet with the total and path, rows with size bars, drill-in on
    folders, an Up a level control and a note when the walk was truncated.
46. Added content search: `/api/files/search?mode=content` walks text files under
    `file_roots` (512 KB per file, 8 MB total, 15 s, skipping binary files) and returns
    matches with the line number and a short snippet; the Files search has a Names /
    Contents switch, matching rows show the highlighted snippet, and tapping one opens
    the text preview with the word highlighted and the hit's line marked.
47. Added an agent compatibility check: `/api/config` now reports `version` and
    `features`; Settings shows the installed agent version, its supported features and
    an update hint when it is old or reports no version; a 404 now names the feature
    that needs a newer agent instead of a bare "not found".
48. Added pinned controls on Home: up to four existing Controls actions (built-ins,
    launch apps and commands) can be pinned from the pin button in Home's toolbar,
    reordered with Edit and dragged, unpinned by swipe or the minus button, and kept in
    UserDefaults; pinned buttons confirm destructive actions and are disabled offline,
    and pins for apps or commands that no longer exist on the PC are dropped.
49. Added Scan document to the Files Upload menu: the iPhone document scanner captures
    and reviews multiple pages, the app turns them into a PDF, asks for a name and uploads
    it with `unique=1` so an existing file is never overwritten.
50. Turned the Live Screen into a full remote control: captures now come from a kept-alive
    System.Drawing helper (scaled to 1920 px wide, JPEG 65) streamed several times a second;
    the view adds hold/two-finger right-click, two-finger scroll (pans when zoomed),
    pinch-to-zoom to 4×, a cursor dot from the agent's `cursor` status, and a toggleable key
    strip with modifiers, arrow keys and text entry.
51. Hardened the capture helper: its script now loads only System.Drawing, sends startup
    errors back as a message, and helper startup failures include the PowerShell error line
    (stderr is kept in a temp file). If the persistent helper cannot start, captures fall
    back to a one-shot PowerShell grab (logged in agent.log) and retry the helper after a
    minute, so the live screen keeps streaming either way.
52. Made the live screen's key strip a pull-up drawer: collapsed to a small grab handle by
    default, pulled up, tapped or toggled from the toolbar keyboard button to reveal the
    keys and text field, and dropped down again to return the space to the screen.
53. Turned the Controls cards into collapsible sections: each card header (icon, title,
    active value and chevron) expands or collapses its body with an animation, so the tab
    opens as a slim list; the expanded sections are remembered in UserDefaults.
54. Added Live screen as a pinnable control on Home: the pin sheet offers it like any other
    action and tapping it on Home opens the live remote directly.
55. Made the Downloads tab useful when nothing is transferring: the agent now also returns
    files finished in the watched folders during the last 24 hours (up to 20, newest
    first) as `source: "recent"`, the app lists them under **Recently downloaded** with
    size and time, and the downloads Live Activity ignores them.
56. Added a download summary card at the top of the Downloads tab: the agent reports the
    bytes and count of files finished in the watched folders since local midnight
    (`today_bytes`, `today_files`), and the app shows them with the current combined download
    rate and a sparkline of the speed sampled on each poll.
57. Kept finished files out of the active transfer list: `/api/downloads` now returns them
    in a separate `recent` array instead of `items`, so they are never shown as transfers
    with spinners or picked up by the downloads Live Activity, including on older app
    builds that don't know about them. The app also drops any `source: "recent"` items it
    still receives inside `items` from an older agent, so mismatched versions show no
    phantom downloads either.
58. Added sorting to the Files browser: a sort menu in the toolbar orders folders and
    search results by name, date modified or size, ascending or descending, with folders
    always first; the choice is saved on the phone and applies to every folder and search.
59. Added agent self-update from the app: the agent reports the version published on GitHub
    (`GET /api/agent/update`) and, on `POST /api/agent/update`, downloads the new
    `pc_commander_server.py`, checks it compiles, replaces its own script, replies with the
    new version and restarts (the tray launcher starts a fresh agent when it exits, and the
    new process retries binding the port for a few seconds). Settings shows the current
    and latest versions and asks before updating. Agent version is now 1.2.
60. Added editing of text files from the Files browser: the text preview gets an Edit
    button (hidden for truncated previews) that switches to a monospaced editor with Save
    and Cancel; Save sends `POST /api/files/save`, which backs the old file up as
    `<name>.bak` and replaces it atomically, and the preview shows a green confirmation
    with the backup name. Agent version is now 1.3.

## Next up (roadmap)

- Lock the app with Face ID.
- Multiple PCs (saved connections with a picker).

## Known gaps

- Funnel/Cloudflare tunnels are set up by hand; `setup.ps1` does not configure them.
