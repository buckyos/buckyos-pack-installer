param([string]$Service, [string]$Gateway, [string]$App, [switch]$Bundled, [string]$CheckBundle,
      [ValidateSet('x64', 'arm64')][string]$Architecture = 'x64')
$ErrorActionPreference = 'Stop'

# BEGIN SHARED VC RUNTIME
function Get-DesktopVCRuntimeMinimum {
    param([string]$Version)
    if (-not $Version) { return [version]'14.52.37025.0' }
    if ($Version -cnotmatch '\A14(?:\.[0-9]{1,5}){3}\z') { throw 'Invalid VC++ runtime requirement.' }
    $minimum = [version]$Version
    if ($minimum.Minor -gt 65535 -or $minimum.Build -gt 65535 -or $minimum.Revision -gt 65535) { throw 'Invalid VC++ runtime requirement.' }
    return $minimum
}

function Read-DesktopVCRuntimeRegistry {
    param([string]$Architecture, [string]$View)
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $View)
    try {
        $key = $base.OpenSubKey("SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\$Architecture")
        if (-not $key) { return }
        try {
            $record = @{}
            foreach ($name in 'Installed', 'Version', 'Major', 'Minor', 'Bld', 'Rbld') {
                $record[$name] = $key.GetValue($name)
            }
            return $record
        } finally { $key.Dispose() }
    } finally { $base.Dispose() }
}

function Get-DesktopVCRuntimeVersion {
    param([string]$Architecture)
    foreach ($view in 'Registry64', 'Registry32') {
        $record = Read-DesktopVCRuntimeRegistry $Architecture $view
        if (-not $record -or $record.Installed -ne 1) { continue }
        foreach ($value in @([string]$record.Version, "$($record.Major).$($record.Minor).$($record.Bld).$($record.Rbld)")) {
            if ($value -match '\Av?(14(?:\.[0-9]{1,5}){3})\z') { return [version]$Matches[1] }
        }
    }
}

function Get-DesktopVCRuntimeStatus {
    param([string]$Architecture, [version]$MinimumVersion)
    $installed = Get-DesktopVCRuntimeVersion $Architecture
    if (-not $installed -or $installed -lt $MinimumVersion) { return 'Install' }
    $system = if ([Environment]::Is64BitProcess) { 'System32' } else { 'Sysnative' }
    foreach ($dll in 'vcruntime140.dll', 'vcruntime140_1.dll', 'msvcp140.dll') {
        if (-not (Test-Path -LiteralPath (Join-Path $env:SystemRoot "$system\$dll") -PathType Leaf)) { return 'Repair' }
    }
    return 'Ready'
}
# END SHARED VC RUNTIME

function Get-OfflineVCRuntimeMinimum {
    param([string[]]$Requirements)
    $minimum = $null
    foreach ($value in $Requirements) {
        if (-not $value) { continue } # This component was not selected.
        $required = if ($value -eq 'legacy') { Get-DesktopVCRuntimeMinimum } else { Get-DesktopVCRuntimeMinimum $value }
        if ($required -gt $minimum) { $minimum = $required }
    }
    if (-not $minimum) { throw 'Missing VC++ runtime requirements.' }
    return $minimum
}

function Get-BundledVCRuntimeVersion {
    param([string]$Path = (Join-Path $PSScriptRoot 'vcredist_x64.exe'))
    # Read the fixed version resource as data. Do not launch the bootstrapper to query it.
    $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
    if ($info.FileMajorPart -ne 14) { throw 'Invalid bundled VC++ v14 redistributable.' }
    return [version]::new($info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart, $info.FilePrivatePart)
}

function Assert-BundledVCRuntimeMinimum {
    param([string]$Path, [version]$Minimum)
    $available = Get-BundledVCRuntimeVersion -Path $Path
    if ($available -lt $Minimum) {
        throw "Bundled VC++ x64 runtime $available is too old. This build requires $Minimum or later."
    }
    Write-Output "Bundled VC++ x64 runtime $available meets the minimum $Minimum."
}

function Get-OfflineVCRuntimeAction {
    param([version]$Minimum, [switch]$Bundled, [string]$Architecture = 'x64')
    $action = Get-DesktopVCRuntimeStatus -Architecture $Architecture -MinimumVersion $Minimum
    if ($action -eq 'Ready') { return 'Ready' }
    if (-not $Bundled) { return 'Manual' }

    $setup = Get-BundledVCRuntimeVersion
    if ($setup -lt $Minimum) { return 'Manual' }
    if ($action -eq 'Repair') {
        # Only the matching version can repair an installation. Never downgrade.
        $installed = Get-DesktopVCRuntimeVersion -Architecture $Architecture
        if ($installed -gt $setup) { return 'Manual' }
        if ($installed -eq $setup) { return 'Repair' }
    }
    return 'Install'
}

try {
    $minimum = Get-OfflineVCRuntimeMinimum @($Service, $Gateway, $App)
    if ($PSBoundParameters.ContainsKey('CheckBundle')) {
        Assert-BundledVCRuntimeMinimum -Path $CheckBundle -Minimum $minimum
        exit 0
    }
    $action = Get-OfflineVCRuntimeAction -Minimum $minimum -Bundled:$Bundled -Architecture $Architecture
    Write-Output "VC++ $Architecture requires $minimum or later. Action: $action."
    # NSIS runs only the requested operation, then invokes this check again.
    switch ($action) {
        'Ready'   { exit 0 }
        'Install' { exit 10 }
        'Repair'  { exit 11 }
        default   { exit 30 }
    }
} catch {
    Write-Output "VC++ $Architecture check failed. $($_.Exception.Message)"
    exit 30
}
