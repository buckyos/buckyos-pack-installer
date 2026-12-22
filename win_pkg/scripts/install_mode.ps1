# Shared by the online installer and the offline NSIS installer. PowerShell 5.1.
function Read-DesktopProfile {
    param([string]$Path)
    if ((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Product profile must not be a link.' }
    if ((Get-Item -LiteralPath $Path).Length -gt 1048576) { throw 'Oversized product profile.' }
    $p = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if (($p.schema_version -isnot [int] -and $p.schema_version -isnot [long]) -or $p.schema_version -ne 1 -or $p.edition -cnotin 'full', 'lite' -or
        $p.capabilities.container -isnot [bool] -or $p.capabilities.user_service_apps -isnot [bool] -or
        $p.capabilities.static_web_apps -isnot [bool]) { throw 'Invalid product profile.' }
    if ($p.edition -ceq 'lite' -and ($p.capabilities.container -or $p.capabilities.user_service_apps -or
        $p.capabilities.max_running_agents -ne 1)) { throw 'Invalid Lite capabilities.' }
    if ($p.edition -ceq 'full' -and (-not $p.capabilities.container -or -not $p.capabilities.user_service_apps -or
        -not $p.capabilities.static_web_apps -or $null -ne $p.capabilities.max_running_agents)) { throw 'Invalid Full capabilities.' }
    return $p
}

function Get-DesktopInstalledEdition {
    param([string]$Root)
    $file = Join-Path $Root 'etc/product.json'
    try { $item = Get-Item -LiteralPath $file -Force -ErrorAction Stop }
    catch [Management.Automation.ItemNotFoundException] { $item = $null }
    if ($item) { return (Read-DesktopProfile $file).edition }
    if ((Test-Path -LiteralPath (Join-Path $Root 'bin/node-daemon/node_daemon.exe')) -or
        ((Test-Path -LiteralPath (Join-Path $Root 'etc/node_identity.json')) -and
        -not (Test-Path -LiteralPath (Join-Path $Root '.online-uninstalled.json'))) -or
        (Test-Path -LiteralPath (Join-Path $Root '.online-installed-version'))) { return 'full' }
    return ''
}

function Invoke-DesktopCommand {
    param([string]$File, [string[]]$Arguments, [int]$Timeout = 20)
    $p = New-Object Diagnostics.Process
    try {
        # Arguments here are fixed command switches, never user input.
        $p.StartInfo.FileName = $File
        $p.StartInfo.Arguments = $Arguments -join ' '
        $p.StartInfo.UseShellExecute = $false
        $p.StartInfo.CreateNoWindow = $true
        $p.StartInfo.RedirectStandardOutput = $true
        $p.StartInfo.RedirectStandardError = $true
        $p.StartInfo.EnvironmentVariables['WSL_UTF8'] = '1'
        if (-not $p.Start()) { throw "Cannot start $File" }
        $stdout = $p.StandardOutput.ReadToEndAsync()
        $stderr = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($Timeout * 1000)) {
            $p.Kill(); $p.WaitForExit()
            return @{ Code = -1; Output = $stdout.GetAwaiter().GetResult(); Error = "Command timed out after $Timeout seconds.`n" + $stderr.GetAwaiter().GetResult() }
        }
        $p.WaitForExit()
        return @{ Code = $p.ExitCode; Output = $stdout.GetAwaiter().GetResult(); Error = $stderr.GetAwaiter().GetResult() }
    } finally { $p.Dispose() }
}

function Find-DesktopProgram {
    param([string]$Name)
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    if ($Name -eq 'wslc.exe') {
        $file = Join-Path $env:ProgramFiles 'WSL/wslc.exe'
        if (Test-Path -LiteralPath $file -PathType Leaf) { return $file }
    }
    if ($Name -in 'docker.exe', 'Docker Desktop.exe') {
        $candidates = @()
        if ($Name -eq 'Docker Desktop.exe') {
            $docker = Find-DesktopProgram 'docker.exe'
            if ($docker) {
                # Also support Docker Desktop installed to a custom directory.
                $candidates += [IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetDirectoryName($docker)) '../../Docker Desktop.exe'))
            }
        }
        $relative = if ($Name -eq 'docker.exe') { 'resources/bin/docker.exe' } else { $Name }
        if ($env:ProgramFiles) { $candidates += Join-Path $env:ProgramFiles "Docker/Docker/$relative" }
        if ($env:LOCALAPPDATA) { $candidates += Join-Path $env:LOCALAPPDATA "Programs/DockerDesktop/$relative" }
        foreach ($file in $candidates) {
            if (Test-Path -LiteralPath $file -PathType Leaf) { return $file }
        }
    }
    return $null
}

function Write-DesktopProbeFailure {
    param([string]$File, [string[]]$Arguments, $Result, [string]$Reason)
    Write-Host ('Container probe failed: "{0}" {1} (exit {2}). {3}' -f $File, ($Arguments -join ' '), $Result.Code, $Reason) -ForegroundColor Yellow
    foreach ($text in @($Result.Output, $Result.Error)) {
        if (-not [string]::IsNullOrWhiteSpace($text)) { Write-Host ([string]$text).Trim() -ForegroundColor Yellow }
    }
}

function Get-DesktopContainerBackend {
    param([string]$Preferred = '', [switch]$Diagnostics)
    $order = if ($Preferred -eq 'docker') { @('docker', 'wslc') } else { @('wslc', 'docker') }
    foreach ($backend in $order) {
        $file = Find-DesktopProgram ($backend + '.exe')
        if (-not $file) {
            if ($Diagnostics) { Write-Host "Container runtime executable not found: $backend.exe" -ForegroundColor Yellow }
            continue
        }
        try {
            if ($backend -eq 'wslc') {
                $r = Invoke-DesktopCommand $file @('system', 'info')
                if ($r.Code -ne 0) {
                    if ($Diagnostics) { Write-DesktopProbeFailure $file @('system', 'info') $r 'WSLC environment check failed.' }
                    continue
                }
                # Local image enumeration contacts the engine without pulling
                # images. Do not depend on English labels in system info output.
                $session = Invoke-DesktopCommand $file @('image', 'ls')
                if ($session.Code -eq 0) { return 'wslc' }
                if ($Diagnostics) { Write-DesktopProbeFailure $file @('image', 'ls') $session 'WSLC engine is unavailable.' }
            } else {
                $r = Invoke-DesktopCommand $file @('info', '--format', '{{.OSType}}')
                if ($r.Code -eq 0 -and $r.Output.Trim() -ceq 'linux') { return 'docker' }
                if ($Diagnostics) { Write-DesktopProbeFailure $file @('info', '--format', '{{.OSType}}') $r 'A working Linux engine is required.' }
            }
        } catch {
            if ($Diagnostics) { Write-Host "Container probe could not run ($file): $($_.Exception.Message)" -ForegroundColor Yellow }
        }
    }
    return ''
}

function Start-DesktopDocker {
    param([int]$Timeout = 120)
    $docker = Find-DesktopProgram 'docker.exe'
    $desktop = Find-DesktopProgram 'Docker Desktop.exe'
    if (-not $docker -or -not $desktop) { return '' }
    try {
        Write-Host "Starting Docker Desktop and waiting for its Linux engine (up to $Timeout seconds)."
        if (-not (Get-Process -Name 'Docker Desktop' -ErrorAction SilentlyContinue)) {
            Start-Process -FilePath $desktop -ErrorAction Stop | Out-Null
        }
        $timer = [Diagnostics.Stopwatch]::StartNew()
        do {
            $remaining = [Math]::Max(1, [int][Math]::Ceiling($Timeout - $timer.Elapsed.TotalSeconds))
            $r = Invoke-DesktopCommand $docker @('info', '--format', '{{.OSType}}') ([Math]::Min(5, $remaining))
            if ($r.Code -eq 0) {
                if ($r.Output.Trim() -ceq 'linux') { return 'docker' }
                Write-Host 'Docker Desktop is using Windows containers. Select Linux containers in Docker Desktop to use Full.' -ForegroundColor Yellow
                return ''
            }
            if ($timer.Elapsed.TotalSeconds -ge $Timeout) { break }
            Start-Sleep -Milliseconds ([int][Math]::Min(2000, [Math]::Max(1, ($Timeout - $timer.Elapsed.TotalSeconds) * 1000)))
        } while ($timer.Elapsed.TotalSeconds -lt $Timeout)
        Write-DesktopProbeFailure $docker @('info', '--format', '{{.OSType}}') $r 'Docker Desktop did not become ready before the startup deadline.'
    } catch {
        Write-Host "Docker Desktop could not start: $($_.Exception.Message)" -ForegroundColor Yellow
    }
    return ''
}

function Select-DesktopMode {
    param([string]$Root, [Parameter(Mandatory)][ValidateSet('full','lite')][string]$Edition, [switch]$Silent)
    $pending = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '.offline-pending'
    if (Test-Path -LiteralPath $pending) {
        $previous = [IO.File]::ReadAllText($pending) | ConvertFrom-Json
        if ($previous.profile -cne $Edition) { throw 'Resume with the same offline edition.' }
    } else {
        $old = Get-DesktopInstalledEdition $Root
        if ($old -and $old -cne $Edition) { throw 'Use the same edition as the existing installation (Lite or Standard).' }
    }
    if ($Edition -ceq 'lite') { return @{ Edition = 'lite'; Backend = '' } }
    $preferred = ''
    $backendFile = Join-Path $Root 'etc/container-runtime'
    if (Test-Path -LiteralPath $backendFile) { $preferred = (Get-Content -LiteralPath $backendFile -Raw).Trim() }
    $backend = Get-DesktopContainerBackend $preferred -Diagnostics
    if (-not $backend -and -not $Silent) { $backend = Start-DesktopDocker }
    if (-not $backend) { throw 'Standard requires WSLC or a working Docker Linux engine. Start the engine and run this package again.' }
    return @{ Edition = 'full'; Backend = $backend }
}

function Set-DesktopMode {
    param([string]$Root, [string]$Profiles, $Mode)
    $source = Join-Path $Profiles ($Mode.Edition + '.json')
    $p = Read-DesktopProfile $source
    if ($p.edition -cne $Mode.Edition) { throw 'Mismatched product profile.' }
    New-Item -ItemType Directory -Path (Join-Path $Root 'etc') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $Root 'etc/product.json'), (ConvertTo-Json $p -Depth 32) + "`n", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $Root 'etc/container-runtime'), [string]$Mode.Backend + "`n", [Text.UTF8Encoding]::new($false))
}
