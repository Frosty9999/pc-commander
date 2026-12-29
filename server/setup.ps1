# PC Commander — one-shot PC setup.
# Paste in PowerShell:
#   irm https://raw.githubusercontent.com/Frosty9999/pc-commander/main/server/setup.ps1 | iex

$ErrorActionPreference = 'Stop'

$base = 'https://raw.githubusercontent.com/Frosty9999/pc-commander/main/server'
$dir = Join-Path $env:USERPROFILE 'PCCommander'
$serverPath = Join-Path $dir 'pc_commander_server.py'
$batPath = Join-Path $dir 'start_agent.bat'

function Find-Python {
    foreach ($name in 'python', 'py') {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue
        if (-not $cmd) { continue }
        try {
            $out = & $cmd.Source --version 2>$null
            if ($LASTEXITCODE -eq 0 -and $out) { return $cmd.Source }
        } catch { }
    }
    return $null
}

Write-Host 'PC Commander setup' -ForegroundColor Cyan

$python = Find-Python
if (-not $python) {
    Write-Host 'Python is not installed. Installing Python 3.12 with winget...'
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        winget install --id Python.Python.3.12 -e --source winget `
            --accept-package-agreements --accept-source-agreements
    }
    $python = Find-Python
    if (-not $python) {
        $guess = Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\python.exe'
        if (Test-Path $guess) { $python = $guess }
    }
    if (-not $python) {
        Write-Host ''
        Write-Host 'Python could not be installed automatically.' -ForegroundColor Yellow
        Write-Host 'Install it from https://www.python.org/downloads/ (tick "Add python.exe to PATH"),'
        Write-Host 'then run this command again.'
        return
    }
}

New-Item -ItemType Directory -Force -Path $dir | Out-Null
$trayPath = Join-Path $dir 'pc_commander_tray.ps1'
$logPath = Join-Path $dir 'agent.log'

# Stop an older agent and its tray, so the freshly downloaded ones start cleanly.
$old = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
    Where-Object {
        $_.CommandLine -and (
            ($_.CommandLine -like '*pc_commander_server.py*' -and $_.Name -match '^pythonw?\.exe$') -or
            ($_.CommandLine -like '*pc_commander_tray.ps1*' -and $_.Name -eq 'powershell.exe')
        )
    }
foreach ($proc in $old) {
    Write-Host "Stopping the running agent (PID $($proc.ProcessId)) ..."
    try { Stop-Process -Id $proc.ProcessId -Force -ErrorAction Stop } catch { }
}
if ($old) { Start-Sleep -Milliseconds 800 }

Write-Host "Downloading the agent to $dir ..."
Invoke-WebRequest -Uri "$base/pc_commander_server.py" -OutFile $serverPath -UseBasicParsing
Invoke-WebRequest -Uri "$base/start_agent.bat" -OutFile $batPath -UseBasicParsing
Invoke-WebRequest -Uri "$base/pc_commander_tray.ps1" -OutFile $trayPath -UseBasicParsing

# Optional: psutil gives richer stats (network rates, battery, faster CPU sampling).
try {
    & $python -m pip install --quiet --disable-pip-version-check psutil 2>$null
} catch { }

# Remember the windowless interpreter for the tray launcher.
$pythonExe = $python
try {
    $resolved = & $python -c "import sys; print(sys.executable)" 2>$null
    if ($LASTEXITCODE -eq 0 -and $resolved) { $pythonExe = "$resolved".Trim() }
} catch { }
$pythonw = Join-Path (Split-Path -Parent $pythonExe) 'pythonw.exe'
if (-not (Test-Path $pythonw)) { $pythonw = $pythonExe }
Set-Content -Path (Join-Path $dir 'python.txt') -Value $pythonw -Encoding ASCII

# Start at login: a logon scheduled task, falling back to the per-user Run key
# when Task Scheduler needs elevation.
$taskCommand = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$trayPath`""
$registered = $false
try {
    & schtasks.exe /Create /TN 'PC Commander Agent' /SC ONLOGON /TR $taskCommand /RL LIMITED /F | Out-Null
    if ($LASTEXITCODE -eq 0) { $registered = $true }
} catch { }
if ($registered) {
    Write-Host 'Registered the PC Commander Agent logon task.' -ForegroundColor DarkGray
} else {
    try {
        $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
        if (-not (Test-Path $runKey)) { New-Item -Path $runKey -Force | Out-Null }
        Set-ItemProperty -Path $runKey -Name 'PCCommanderAgent' -Value $taskCommand -ErrorAction Stop
        $registered = $true
        Write-Host 'Registered the agent to start at login (per-user Run entry).' -ForegroundColor DarkGray
    } catch { }
}
if (-not $registered) {
    Write-Host 'Could not register automatic start. Use start_agent.bat, or run this command again.' -ForegroundColor Yellow
}

# Launch the background agent with its tray icon now.
Start-Process -FilePath 'powershell.exe' `
    -ArgumentList @('-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', $trayPath) `
    -WindowStyle Hidden | Out-Null
Start-Sleep -Seconds 2

Write-Host ''
Write-Host 'The agent is now running in the background with a tray icon.' -ForegroundColor Green
Write-Host 'Tray icon (under the hidden icons arrow): Open logs / Quit.' -ForegroundColor DarkGray
Write-Host 'To update or restart it later, run this same command again.' -ForegroundColor DarkGray
Write-Host "Manual foreground start: $batPath" -ForegroundColor DarkGray
Write-Host ''
if (Test-Path $logPath) {
    Write-Host '--- agent.log ---' -ForegroundColor DarkGray
    Get-Content -Path $logPath -Tail 25
}
