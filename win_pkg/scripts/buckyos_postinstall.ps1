$ErrorActionPreference = "Stop"

# BEGIN SHARED NODE TASK
function Register-NodeKeepalive {
    param([string]$Loader, [string]$NodeDaemon)
    $TaskName = 'BuckyOSNodeDaemonKeepAlive'
    $LoaderArguments = '//B //NoLogo "{0}" "{1}"' -f $Loader, $NodeDaemon
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $logon = if ($identity.IsSystem) { 'ServiceAccount' } else { 'Interactive' }
    $principal = New-ScheduledTaskPrincipal -UserId $identity.User.Value -LogonType $logon
    $action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument $LoaderArguments
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval ([TimeSpan]::FromMinutes(1))
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
    Start-ScheduledTask -TaskName $TaskName
    return 'wscript.exe ' + $LoaderArguments
}
# END SHARED NODE TASK

$HookDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ScriptsDir = Split-Path -Parent $HookDir
$Root = Split-Path -Parent $ScriptsDir

$TaskName = "BuckyOSNodeDaemonKeepAlive"
$Loader = Join-Path $ScriptsDir "node_daemon_loader.vbs"
$NodeDaemon = Join-Path $Root "bin\node-daemon\node_daemon.exe"

$RunKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
try {
    $RunCommand = Register-NodeKeepalive $Loader $NodeDaemon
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
