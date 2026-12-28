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

# Stop an older agent that may still be holding the port, so the freshly
# downloaded one is the one that starts below.
$running = Get-CimInstance Win32_Process -Filter "Name = 'python.exe' OR Name = 'pythonw.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -and $_.CommandLine -like '*pc_commander_server.py*' }
foreach ($proc in $running) {
    Write-Host "Stopping the running agent (PID $($proc.ProcessId)) ..."
    try { Stop-Process -Id $proc.ProcessId -Force -ErrorAction Stop } catch { }
}
if ($running) { Start-Sleep -Milliseconds 800 }

Write-Host "Downloading the agent to $dir ..."
Invoke-WebRequest -Uri "$base/pc_commander_server.py" -OutFile $serverPath -UseBasicParsing
Invoke-WebRequest -Uri "$base/start_agent.bat" -OutFile $batPath -UseBasicParsing

# Optional: psutil gives richer stats (network rates, battery, faster CPU sampling).
try {
    & $python -m pip install --quiet --disable-pip-version-check psutil 2>$null
} catch { }

Write-Host ''
Write-Host 'Starting the agent. Keep this window open while you use the app.' -ForegroundColor Green
Write-Host "Next time, double-click: $batPath" -ForegroundColor DarkGray
Write-Host ''
& $python $serverPath
