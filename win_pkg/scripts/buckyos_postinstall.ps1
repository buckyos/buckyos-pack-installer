$ErrorActionPreference = "Stop"

$HookDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ScriptsDir = Split-Path -Parent $HookDir
$Root = Split-Path -Parent $ScriptsDir

$TaskName = "BuckyOSNodeDaemonKeepAlive"
$Loader = Join-Path $ScriptsDir "node_daemon_loader.vbs"
$NodeDaemon = Join-Path $Root "bin\node-daemon\node_daemon.exe"
$RunCommand = 'wscript.exe //B //NoLogo "{0}" "{1}"' -f $Loader, $NodeDaemon

& schtasks.exe /Create /TN $TaskName /SC MINUTE /MO 1 /F /TR $RunCommand
if ($LASTEXITCODE -ne 0) {
  exit $LASTEXITCODE
}

& schtasks.exe /Run /TN $TaskName
if ($LASTEXITCODE -ne 0) {
  exit $LASTEXITCODE
}

$RunKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
New-Item -Path $RunKey -Force | Out-Null
Set-ItemProperty -Path $RunKey -Name "BuckyOSDaemon" -Value $RunCommand

for ($i = 0; $i -lt 30; $i++) {
    if (Get-CimInstance Win32_Process -Filter "Name='node_daemon.exe'" | Where-Object { $_.ExecutablePath -eq $NodeDaemon }) {
        exit 0
    }
    Start-Sleep -Seconds 1
}
throw "The installed node_daemon did not start at $NodeDaemon"
