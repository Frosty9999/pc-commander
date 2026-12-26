# PC Commander

Control and monitor a Windows 11 PC from an iPhone.

- `server/pc_commander_server.py` — the agent that runs on the PC (Python, standard library only).
- `PC Commander/` — the SwiftUI iOS app.

## 1. Start the agent on the PC

On the PC, open PowerShell (press Win, type "PowerShell", Enter) and paste this one line:

```powershell
cd $env:USERPROFILE\Downloads; irm https://raw.githubusercontent.com/Frosty9999/pc-commander/main/server/pc_commander_server.py -OutFile pc_commander_server.py; python pc_commander_server.py
```

It downloads the agent into your Downloads folder and starts it. If Windows says
`python` is not recognized, install Python first with
`winget install Python.Python.3.12`, close and reopen PowerShell, then run the line
again (or use `py` instead of `python`).

After the first run, the file is already in Downloads and you can restart the agent with:

```powershell
cd $env:USERPROFILE\Downloads; python pc_commander_server.py
```

The agent creates `config.json` next to itself with a random pairing token and prints the
address(es) and token. Press `Ctrl+C` to stop.


## 2. Tailscale (for access from anywhere)

Install Tailscale on the PC and on the iPhone and sign in to both with the same account.
The PC's `100.x.x.x` address then works from anywhere. On home Wi-Fi the `192.168.x.x`
address also works without Tailscale.

## 3. Connect the app

Open the app, enter the address (e.g. `100.64.0.5:8765`) and the token, then tap
Connect.

## Configuration (`server/config.json`)

| Key | Purpose |
|---|---|
| `port` | HTTP port, default `8765` |
| `token` | Pairing token, generated on first run |
| `download_dirs` | Folders scanned for active downloads |
| `qbittorrent` | Optional `{ "url", "username", "password" }` for the qBittorrent WebUI |
| `apps` | `{ "Display name": "C:\\path\\to\\app.exe" }` shown as launch buttons |
| `commands` | `{ "Display name": "command line" }` shown as command buttons; nothing else can run |

## Install on the iPhone (sideload)

Build the app in Xcode (or export an `.ipa`), then install with AltStore or Sideloadly
and a free Apple ID. The signature expires after 7 days; AltStore re-signs over Wi-Fi.
