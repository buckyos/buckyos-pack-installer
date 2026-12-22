param([ValidateSet('Select', 'Apply')][string]$Action, [string]$Root,
      [string]$State, [switch]$Silent)
$ErrorActionPreference = 'Stop'
try {
    . (Join-Path $PSScriptRoot 'install_mode.ps1')
    if ($Action -eq 'Select') {
        $profile = Read-DesktopProfile (Join-Path $PSScriptRoot 'product.json')
        $mode = Select-DesktopMode $Root -Edition $profile.edition -Silent:$Silent
        [IO.File]::WriteAllText($State, (ConvertTo-Json $mode), [Text.UTF8Encoding]::new($false))
    } else {
        $mode = Get-Content -LiteralPath $State -Raw -Encoding UTF8 | ConvertFrom-Json
        $product = Read-DesktopProfile (Join-Path $Root 'etc/product.json')
        if ($mode.Edition -cne $product.edition) { throw 'Installed product differs from the package.' }
        [IO.File]::WriteAllText((Join-Path $Root 'etc/container-runtime'), [string]$mode.Backend + "`n", [Text.UTF8Encoding]::new($false))
    }
    exit 0
} catch [OperationCanceledException] {
    Write-Host $_.Exception.Message
    if (-not $Silent) {
        Add-Type -AssemblyName System.Windows.Forms
        [Windows.Forms.MessageBox]::Show($_.Exception.Message, 'BuckyOS installation stopped', 'OK', 'Information') | Out-Null
    }
    exit 21
} catch {
    Write-Host $_.Exception.Message
    if (-not $Silent) {
        Add-Type -AssemblyName System.Windows.Forms
        [Windows.Forms.MessageBox]::Show($_.Exception.Message, 'BuckyOS installation failed', 'OK', 'Error') | Out-Null
    }
    exit 21
}
