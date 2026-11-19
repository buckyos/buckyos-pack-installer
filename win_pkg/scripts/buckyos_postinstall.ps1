$ErrorActionPreference = "Stop"

$HookDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ScriptsDir = Split-Path -Parent $HookDir
$Root = Split-Path -Parent $ScriptsDir

$TaskName = "BuckyOSNodeDaemonKeepAlive"
$Loader = Join-Path $ScriptsDir "node_daemon_loader.vbs"
$NodeDaemon = Join-Path $Root "bin\node-daemon\node_daemon.exe"
$RunCommand = 'wscript.exe //B //NoLogo "{0}" "{1}"' -f $Loader, $NodeDaemon

$RunKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
try {
    & schtasks.exe /Create /TN $TaskName /SC MINUTE /MO 1 /F /TR $RunCommand
    if ($LASTEXITCODE -ne 0) { throw 'Cannot register node keepalive task' }
    & schtasks.exe /Run /TN $TaskName
    if ($LASTEXITCODE -ne 0) { throw 'Cannot start node keepalive task' }
    for ($i = 0; $i -lt 30; $i++) {
        if (Get-CimInstance Win32_Process -Filter "Name='node_daemon.exe'" | Where-Object { $_.ExecutablePath -eq $NodeDaemon }) {
            if (-not (Test-Path -LiteralPath $RunKey)) { New-Item -Path $RunKey | Out-Null }
            Set-ItemProperty -Path $RunKey -Name "BuckyOSDaemon" -Value $RunCommand
            exit 0
        }
        Start-Sleep -Seconds 1
    }
    throw "The installed node_daemon did not start at $NodeDaemon"
} catch {
    $failure = $_
    if (Get-ScheduledTask | Where-Object { $_.TaskName -eq $TaskName -and $_.TaskPath -eq '\' }) {
        Disable-ScheduledTask -TaskName $TaskName | Out-Null
        Stop-ScheduledTask -TaskName $TaskName
    }
    if (Test-Path -LiteralPath $RunKey -ErrorAction Stop) {
        $key = Get-Item -LiteralPath $RunKey -ErrorAction Stop
        if ($key.GetValueNames() -contains 'BuckyOSDaemon') {
            Remove-ItemProperty -LiteralPath $RunKey -Name BuckyOSDaemon -ErrorAction Stop
        }
    }
    Get-CimInstance Win32_Process | Where-Object {
        $_.ExecutablePath -and $_.ExecutablePath.StartsWith($Root + '\', [StringComparison]::OrdinalIgnoreCase)
    } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    throw $failure
}
