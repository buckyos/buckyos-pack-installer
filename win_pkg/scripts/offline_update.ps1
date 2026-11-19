param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Build, [switch]$Silent)
$ErrorActionPreference = 'Stop'
try {
    $Root = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    $prefix = $Root + '\'
    $pending = $Root + '.offline-pending'
    . (Join-Path $PSScriptRoot 'desktop-mode/install_mode.ps1')
    $selection = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'desktop-mode/state.json') | ConvertFrom-Json
    $profile = $selection.Edition
    if ($profile -notin 'full','lite') { throw "Invalid selected profile $profile" }
    $mode = if ($Silent) { 'silent' } else { 'interactive' }
    $security = if ($env:BUCKYOS_SECURITY_ROOT) { $env:BUCKYOS_SECURITY_ROOT } else { Join-Path $Root security }
    $updater = Join-Path $PSScriptRoot 'node_updater.exe'
    if ((& $updater --version) -cne $Build -or $LASTEXITCODE -ne 0) { throw 'Wrong target node_updater build' }
    function Invoke-Updater([string]$phase) {
        $result = Join-Path $PSScriptRoot ($phase + '.json')
        & $updater $phase --root $Root --target-build $Build --mode $mode --profile $profile --security-root $security --result $result | Out-Host
        $code = $LASTEXITCODE
        $report = Get-Content -LiteralPath $result -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($report.target_build -cne $Build) { throw 'Updater target build mismatch' }
        if ($code -eq 0 -and $report.status -ceq 'success') { return 'success' }
        [Console]::Error.WriteLine(($report | ConvertTo-Json -Depth 10))
        if ($report.status -cnotin "migration_failed","unsupported_schema") { return "incomplete" }
        if ($report.recovery -cin "unchanged","rolled_back") { return [string]$report.recovery }
        return "incomplete"
    }
    function Get-Writers {
        $pids = @{}
        $records = Join-Path $Root 'local\app_native'
        if (Test-Path -LiteralPath $records) {
            Get-ChildItem -LiteralPath $records -Filter '*.json' | Where-Object { $_.Name -notlike '*.failure.json' } | ForEach-Object {
                $record = Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($record.pid) { $pids[[int]$record.pid] = $true }
            }
        }
        Get-CimInstance Win32_Process | Where-Object {
            ($_.ExecutablePath -and $_.ExecutablePath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) -or
            ($pids.ContainsKey([int]$_.ProcessId) -and $_.Name -in 'opendan.exe','deno.exe')
        }
    }
    if (Test-Path -LiteralPath ($Root + '.online-pending.json')) { throw 'Complete the pending online installation first' }
    $resuming = Test-Path -LiteralPath $pending
    $existing = (Test-Path -LiteralPath $Root) -and @(Get-ChildItem -LiteralPath $Root -Force).Count -gt 0
    if ($resuming) {
        $previous = [IO.File]::ReadAllText($pending) | ConvertFrom-Json
        if ($previous.target_build -cne $Build -or $previous.profile -cne $profile) { throw "Reinstall pending offline build $($previous.target_build) and profile $($previous.profile)" }
        if ($env:BUCKYOS_SECURITY_ROOT -and $security -ne $previous.security_root) { throw 'Pending security directory differs' }
        $security = $previous.security_root
    } else {
        if ($existing -and (Invoke-Updater 'preflight') -cne 'success') { throw 'Application compatibility preflight failed' }
        $file = [IO.File]::Open($pending, 'CreateNew', 'Write', 'None')
        try {
            $record = @{ target_build = $Build; profile = $profile; security_root = $security } | ConvertTo-Json -Compress
            $bytes = [Text.Encoding]::UTF8.GetBytes($record)
            $file.Write($bytes, 0, $bytes.Length)
            $file.Flush($true)
        } finally { $file.Dispose() }
    }
    if (!$existing -and !$resuming) { exit 0 }
    $name = 'BuckyOSNodeDaemonKeepAlive'
    $task = Get-ScheduledTask | Where-Object { $_.TaskName -eq $name -and $_.TaskPath -eq '\' }
    $wasRunning = @(Get-Writers | Where-Object Name -eq 'node_daemon.exe').Count -ne 0
    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    $login = (Get-ItemProperty $runKey -ErrorAction SilentlyContinue).BuckyOSDaemon
    if ($task) {
        Disable-ScheduledTask -TaskName $name | Out-Null
        Stop-ScheduledTask -TaskName $name
        if ((Get-ScheduledTask -TaskName $name).State -ne 'Disabled') { throw 'Keepalive task is still enabled' }
    }
    if ($login) { Remove-ItemProperty $runKey -Name BuckyOSDaemon }
    foreach ($writer in Get-Writers) {
        Stop-Process -Id $writer.ProcessId -Force -ErrorAction SilentlyContinue
    }
    for ($i=0; $i -lt 50 -and @(Get-Writers).Count; $i++) { Start-Sleep -Milliseconds 100 }
    if (@(Get-Writers).Count) { throw 'BuckyOS writers are still running' }
    if ($profile -eq 'full') {
        $backend = $selection.Backend
        $oldBackend = Join-Path $Root 'etc/container-runtime'
        if (Test-Path -LiteralPath $oldBackend) {
            $installed = (Get-Content -LiteralPath $oldBackend -Raw).Trim()
            if ($installed) { $backend = $installed }
        }
        if ($backend -cnotin 'docker','wslc') { throw "Unknown installed container runtime $backend" }
        $engine = Find-DesktopProgram ($backend + '.exe')
        if (!$engine) { throw "Cannot verify writers in the installed $backend runtime" }
        function Get-AppContainers {
            $query = if ($backend -eq 'wslc') { @('container','ls','-a','--filter','label=buckyos.app_instance_id','--format','json') }
                     else { @('ps','-aq','--filter','label=buckyos.app_instance_id') }
            $response = Invoke-DesktopCommand $engine $query
            if ($response.Code -ne 0) { throw "Cannot enumerate application containers: $($response.Error)" }
            if ([string]::IsNullOrWhiteSpace($response.Output)) { return }
            if ($backend -eq 'wslc') {
                try { $rows = @($response.Output | ConvertFrom-Json -ErrorAction Stop) }
                catch { $rows = @($response.Output -split '\r?\n' | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json -ErrorAction Stop }) }
                $ids = @($rows | ForEach-Object { $_.ID })
            } else { $ids = @($response.Output -split '\s+' | Where-Object { $_ }) }
            foreach ($id in $ids) {
                if ($id -isnot [string] -or $id -cnotmatch '\A[0-9a-f]+\z') { throw 'Invalid labelled container ID' }
                $id
            }
        }
        $ids = @(Get-AppContainers)
        if ($ids.Count) {
            $stop = Invoke-DesktopCommand $engine (@('rm','-f') + $ids)
            if ($stop.Code -ne 0) { throw "Cannot stop application containers: $($stop.Error)" }
        }
        if (@(Get-AppContainers).Count) { throw 'Cannot confirm all containers stopped' }
    }
    $recovery = Invoke-Updater 'migrate'
    if ($recovery -cne 'success') {
        if (!$resuming -and $recovery -in 'unchanged','rolled_back') {
            if ($login) { Set-ItemProperty $runKey -Name BuckyOSDaemon -Value $login }
            if ($task -and $task.State -ne 'Disabled') { Enable-ScheduledTask -TaskName $name | Out-Null }
            if ($wasRunning -and $task) { Start-ScheduledTask -TaskName $name }
            elseif ($wasRunning) { throw 'Start the old runtime manually before retrying' }
            Remove-Item -LiteralPath $pending
        }
        throw "Node migration failed ($recovery)"
    }
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 50
}
