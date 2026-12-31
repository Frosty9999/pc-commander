# PC Commander — background tray launcher.
# Started by setup.ps1 (logon scheduled task). Runs the agent hidden with
# pythonw and shows a tray icon with Open logs and Quit.

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:serverPath = Join-Path $script:dir 'pc_commander_server.py'
$script:logPath = Join-Path $script:dir 'agent.log'

function Find-PythonWindowless {
    $file = Join-Path $script:dir 'python.txt'
    if (Test-Path $file) {
        $saved = Get-Content $file -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($saved) {
            $saved = $saved.Trim()
            if (Test-Path $saved) { return $saved }
        }
    }
    foreach ($name in 'pythonw.exe', 'python.exe') {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue
        if ($cmd) { return $cmd.Source }
    }
    return $null
}

$python = Find-PythonWindowless
if (-not $python) {
    [System.Windows.Forms.MessageBox]::Show(
        'Python was not found. Run the PC Commander setup command again.',
        'PC Commander') | Out-Null
    return
}

if (-not (Test-Path $script:logPath)) {
    New-Item -ItemType File -Path $script:logPath -Force | Out-Null
}

$script:quitting = $false

function Start-Agent {
    # The agent checks this so a self-update can simply exit and be restarted here.
    $env:PC_COMMANDER_TRAY = '1'
    return Start-Process -FilePath $python `
        -ArgumentList "`"$($script:serverPath)`"" `
        -WorkingDirectory $script:dir -WindowStyle Hidden -PassThru
}

$script:agent = Start-Agent

$script:notify = New-Object System.Windows.Forms.NotifyIcon
$script:notify.Icon = [System.Drawing.SystemIcons]::Application
$script:notify.Text = 'PC Commander agent'

$menu = New-Object System.Windows.Forms.ContextMenuStrip

$openLogs = New-Object System.Windows.Forms.ToolStripMenuItem
$openLogs.Text = 'Open logs'
$openLogs.Add_Click({
    try {
        if (-not (Test-Path $script:logPath)) {
            New-Item -ItemType File -Path $script:logPath -Force | Out-Null
        }
        Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$($script:logPath)`""
    } catch { }
})

$quit = New-Object System.Windows.Forms.ToolStripMenuItem
$quit.Text = 'Quit'
$quit.Add_Click({
    $script:quitting = $true
    try { if ($script:watch) { $script:watch.Stop() } } catch { }
    try {
        if ($script:agent -and -not $script:agent.HasExited) {
            Stop-Process -Id $script:agent.Id -Force -ErrorAction SilentlyContinue
        }
    } catch { }
    try {
        $script:notify.Visible = $false
        $script:notify.Dispose()
    } catch { }
    [System.Windows.Forms.Application]::Exit()
})

[void]$menu.Items.Add($openLogs)
[void]$menu.Items.Add($quit)
$script:notify.ContextMenuStrip = $menu
$script:notify.Visible = $true

# Keep a fresh agent running: a self-update stops the old process and expects one back.
$script:watch = New-Object System.Windows.Forms.Timer
$script:watch.Interval = 2000
$script:watch.Add_Tick({
    if ($script:quitting) { return }
    try {
        if (-not $script:agent -or $script:agent.HasExited) {
            $script:agent = Start-Agent
        }
    } catch { }
})
$script:watch.Start()

[System.Windows.Forms.Application]::Run((New-Object System.Windows.Forms.ApplicationContext))
try { $script:watch.Stop() } catch { }

# If the tray ends some other way, don't leave the agent orphaned.
try {
    if ($script:agent -and -not $script:agent.HasExited) {
        Stop-Process -Id $script:agent.Id -Force -ErrorAction SilentlyContinue
    }
} catch { }
