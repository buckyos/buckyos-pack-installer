$ErrorActionPreference = 'Stop'
# Load the installer's own functions only. Never start a bootstrapper or touch the host registry.
$helper = Join-Path $PSScriptRoot '../win_pkg/scripts/vc_runtime.ps1'
$tokens = $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($helper, [ref]$tokens, [ref]$errors)
if ($errors) { throw $errors[0] }
foreach ($statement in $ast.EndBlock.Statements) {
    if ($statement -is [Management.Automation.Language.FunctionDefinitionAst]) {
        . ([scriptblock]::Create($statement.Extent.Text))
    }
}

function Read-DesktopVCRuntimeRegistry {
    param($Architecture, $View)
    if ($Architecture -cne $script:ExpectedArchitecture) { throw "Wrong architecture $Architecture" }
    return $script:Registry[$View]
}
function Test-Path {
    param($LiteralPath, $PathType)
    if ($PathType -ne 'Leaf') { throw "Invalid file check $LiteralPath" }
    return [IO.Path]::GetFileName($LiteralPath) -ne $script:Missing
}
function Get-BundledVCRuntimeVersion {
    param([string]$Path)
    if ($Path -and $Path -ne 'fixture.exe') { throw "Unexpected bundle path $Path" }
    return $script:Setup
}

function Assert-Action {
    param([string]$Expected, [version]$Bundle)
    $script:Setup = $Bundle
    $action = Get-OfflineVCRuntimeAction -Minimum $script:Required -Bundled:([bool]$Bundle)
    if ($action -ne $Expected) { throw "Expected $Expected, got $action with bundle $Bundle at line $($MyInvocation.ScriptLineNumber)" }
}

$env:SystemRoot = $PSScriptRoot
$script:ExpectedArchitecture = 'x64'
$legacy = Get-DesktopVCRuntimeMinimum
foreach ($case in @(
    @{ Selected = @('legacy', 'legacy', 'legacy'); Expected = $legacy }
    @{ Selected = @('14.1.0.0', 'legacy', ''); Expected = $legacy }
    @{ Selected = @('legacy', '', '14.65535.0.0'); Expected = [version]'14.65535.0.0' }
    @{ Selected = @('', '', '14.9.1.0'); Expected = [version]'14.9.1.0' }
    @{ Selected = @('14.9.22222.1', '14.10.11111.10', '14.10.11111.9'); Expected = [version]'14.10.11111.10' }
)) {
    $actual = Get-OfflineVCRuntimeMinimum $case.Selected
    if ($actual -ne $case.Expected) { throw "Wrong version $actual for $($case.Selected)" }
}
$script:Required = Get-DesktopVCRuntimeMinimum '14.50.12345.10'
$script:Setup = [version]'14.50.12345.9'
try {
    Assert-BundledVCRuntimeMinimum 'fixture.exe' $script:Required
    throw 'Packaging accepted an outdated VC++ runtime'
} catch {
    if ($_.Exception.Message -notlike '*14.50.12345.9*too old*14.50.12345.10*') { throw }
}
$script:Setup = $script:Required
Assert-BundledVCRuntimeMinimum 'fixture.exe' $script:Required | Out-Null
$script:Registry = @{}
Assert-Action Manual
Assert-Action Manual '14.50.12345.9'
Assert-Action Install '14.50.12345.10'
$script:Registry.Registry64 = @{ Installed = 1; Version = 'v14.9.9999.0' }
$script:Registry.Registry32 = @{ Installed = 1; Version = 'v14.52.37025.0' }
Assert-Action Install '14.50.12345.10'
$script:Registry.Registry64.Version = 'v14.50.12345.9'
Assert-Action Install '14.50.12345.10'
$script:Registry.Registry64.Version = 'v14.50.12345.10'
Assert-Action Ready '14.51.20000.0'
Assert-Action Ready
foreach ($script:Missing in 'vcruntime140_1.dll', 'vcruntime140.dll', 'msvcp140.dll') {
    Assert-Action Repair '14.50.12345.10'
    Assert-Action Install '14.51.20000.0'
    Assert-Action Manual
}
$script:Registry.Registry64 = @{ Installed = 1; Major = 14; Minor = 51; Bld = 20000; Rbld = 1 }
Assert-Action Manual '14.51.20000.0'
Assert-Action Repair '14.51.20000.1'
$script:Missing = $null
Assert-Action Ready '14.50.12345.10'
$script:Registry.Registry64 = $null
Assert-Action Ready
$script:Registry.Registry32.Version = 'broken'
Assert-Action Install '14.51.20000.0'
$script:Registry.Registry32 = @{ Installed = 0; Version = 'v14.52.37025.0' }
Assert-Action Install '14.51.20000.0'
$script:ExpectedArchitecture = 'arm64'
$script:Registry.Registry64 = @{ Installed = 1; Version = 'v14.52.37025.0' }
if ((Get-OfflineVCRuntimeAction -Minimum $script:Required -Architecture arm64) -ne 'Ready') {
    throw 'ARM64 runtime was not detected'
}
