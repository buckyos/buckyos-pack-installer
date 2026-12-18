$ErrorActionPreference = "Stop"

# BEGIN SHARED NODE TASK
function Register-NodeKeepalive {
    param([string]$Loader, [string]$NodeDaemon)
    $TaskName = 'BuckyOSNodeDaemonKeepAlive'
    $LoaderArguments = '//B //NoLogo "{0}" "{1}"' -f $Loader, $NodeDaemon
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $logon = if ($identity.IsSystem) { 'ServiceAccount' } else { 'Interactive' }
    # COMPUTER\user, not the SID: a user named like the computer is otherwise taken for it.
    $principal = New-ScheduledTaskPrincipal -UserId $identity.Name -LogonType $logon
    $action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument $LoaderArguments
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval ([TimeSpan]::FromMinutes(1))
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
    if (-not $identity.IsSystem) {
        # Stopping BuckyOS disables this task and starting it enables it again. The task
        # runs as this user with limited rights, so let the user's own unelevated processes
        # (the client, node_updater) change it as if they had registered it themselves.
        $scheduler = New-Object -ComObject Schedule.Service
        $scheduler.Connect()
        $registered = $scheduler.GetFolder('\').GetTask($TaskName)
        # Registering over an existing task keeps its security: add the entry once.
        $dacl = $registered.GetSecurityDescriptor(4)
        $entry = '(A;;FA;;;{0})' -f $identity.User.Value
        if (-not $dacl.Contains($entry)) { $registered.SetSecurityDescriptor($dacl + $entry, 0) }
    }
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
