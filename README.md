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

1. Finds Python (`python` or `py`), and installs Python 3.12 with `winget` if it is missing.
2. Downloads `pc_commander_server.py` and `start_agent.bat` into `%USERPROFILE%\PCCommander`.
3. Installs `psutil` if pip is available (enables network rate, battery, faster CPU sampling).
4. Starts the agent.

The agent window prints its addresses and the **pairing token**. Keep the window open
while using the app. Next time, double-click `%USERPROFILE%\PCCommander\start_agent.bat`,
or copy a shortcut into `shell:startup` so it runs at login.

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
| **Home** | Online status and host name; CPU % with 60-sample sparkline; memory % with sparkline and used/total; storage per disk; network download/upload rates; uptime and battery. Polls every 1.5 s while reachable, backs off to 4 s when offline. Pull to refresh. When the PC is offline it shows a **Wake PC** button (Wake-on-LAN magic packet) and a setup guide for enabling WoL in Windows. The folder button in the top-right opens the **Files** browser: list folders under the configured roots, open subfolders, preview images, and save files to the phone. |
| **Downloads** | Active transfers: files still growing in watched folders (`.crdownload`, `.part`, `.tmp`, `.download`, or modified in the last 3 minutes, with speed from size deltas) and qBittorrent torrents (progress bar, size, speed, ETA). |
| **Processes** | Top processes by memory and CPU (up to 15 of each, merged), sorted by memory or CPU, refreshed every 2.5 s. Each row has an **End** button that asks for confirmation before terminating that PID. |
| **Controls** | Media and volume keys (play/pause, prev, next, volume −/+, mute); lock, sleep, restart and shut down (restart/shutdown ask for confirmation); **Sleep timer** (sleep or shut down after 15 min, 30 min, 1 hour or 2 hours, with a live countdown and Cancel); **Touchpad** (drag to move the cursor, tap to left-click, two-finger tap to right-click, two-finger drag to scroll, plus explicit Left/Right click buttons); **Keyboard** (a text field to type on the PC plus a key bar with Enter, Esc, Tab, Backspace, arrows and Ctrl+C/V/A); **Capture screenshot** to view the PC's display in the app; launch buttons for whitelisted apps; buttons for whitelisted commands. |
| **Settings** | Address (editable), masked token with copy button, connection status, **Launch buttons** manager (add, rename and remove whitelisted apps and commands; saved to the PC's `config.json`), instructions to run the agent, and the PC's allowed apps and commands. |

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

## Agent HTTP API

All endpoints except `/api/ping` require the header `X-PC-Token: <token>`
(checked with a constant-time compare).

| Method | Path | Returns |
|---|---|---|
| GET | `/api/ping` | `{ ok, host }` — reachability check, no auth |
| GET | `/api/status` | Current snapshot: `host`, `os`, `uptime`, `cpu`, `cores`, `memory_used`, `memory_total`, `memory_percent`, `disks[]`, `network{rx_rate,tx_rate}`, `battery{percent,plugged}`, `time` |
| GET | `/api/downloads` | `{ items: [...], time }` — disk items have `name`, `size`, `rate`, `modified`, `source: "disk"`; torrents add `done`, `progress`, `eta`, `state`, `source: "qbittorrent"` |
| GET | `/api/config` | `{ apps: [names], commands: [names], host, mac_address }` |
| GET | `/api/processes` | `{ processes: [{ pid, name, memory, cpu }], time }` — top 15 by memory merged with top 15 by CPU |
| GET | `/api/screenshot` | JPEG image of the PC's primary display (not JSON) |
| GET | `/api/files?path=` | `{ path, parent, roots, entries: [{ name, path, is_dir, size, modified }] }` — lists a folder inside `file_roots`; empty `path` = the default root. 403 when outside the roots |
| GET | `/api/files/download?path=` | Raw bytes of a file inside `file_roots` with `Content-Disposition: attachment` |
| GET | `/api/timer` | `{ active, action, remaining, total, ends_at }` — current sleep timer state and seconds left |
| POST | `/api/timer` | Body `{ "action": "sleep" \| "shutdown", "delay_seconds": 900 }` → `{ ok, message, timer }`; schedules the action (1 s–24 h) |
| POST | `/api/timer/cancel` | Cancels the timer → `{ ok, message, timer }` |
| GET | `/api/shortcuts` | `{ apps: [{ name, target }], commands: [{ name, target }] }` — whitelisted launch buttons with their paths/lines |
| POST | `/api/shortcuts` | Body `{ "op": "add", "kind": "app" \| "command", "name": "...", "target": "..." }`, `{ "op": "rename", "kind": "...", "old_name": "...", "new_name": "..." }` or `{ "op": "remove", "kind": "...", "name": "..." }` → `{ ok, message, apps, commands }`; saved to `config.json` |
| POST | `/api/action` | Body `{ "action": "..." }` → `{ ok, message }` or `{ ok: false, error }` (HTTP 400) |
| POST | `/api/processes/kill` | Body `{ "pid": 1234, "name": "chrome.exe" }` → ends that one process. The name must still match the PID, and the agent refuses to end itself |
| POST | `/api/mouse` | Body `{ "command": "move", "dx": 12, "dy": -4 }`, `{ "command": "click", "button": "left" \| "right" }` or `{ "command": "scroll", "dy": 3 }` (wheel notches, positive = up) → moves the cursor, clicks or scrolls on Windows |
| POST | `/api/keyboard` | Body `{ "command": "text", "text": "hello" }` types Unicode text into the focused window (max 2000 chars; newline = Enter, tab = Tab), or `{ "command": "key", "key": "c", "modifiers": ["ctrl"] }` presses a key / shortcut. Keys: enter, esc, tab, backspace, delete, up, down, left, right, home, end, space, or a letter/digit. Modifiers: ctrl, alt, shift, win |

Actions: `play_pause`, `next`, `previous`, `stop`, `volume_up`, `volume_down`, `mute`,
`lock`, `sleep`, `shutdown`, `restart`, `cancel_power`, `launch:<app name>`,
`command:<command name>`. Anything else is rejected.

## Configuration (`server/config.json`)

| Key | Purpose |
|---|---|
| `port` | HTTP port, default `8765` |
| `token` | Pairing token, generated on first run |
| `download_dirs` | Folders scanned for active downloads (default: the user's Downloads folder) |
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

## Next up (roadmap)

- Lock the app with Face ID.
- Multiple PCs (saved connections with a picker).

## Known gaps

- Funnel/Cloudflare tunnels are set up by hand; `setup.ps1` does not configure them.
