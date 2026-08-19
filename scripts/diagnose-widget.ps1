[CmdletBinding()]
param([switch]$SkipAccountCheck)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'QuotaWidget.Core.psm1') -Force

$result = [ordered]@{
    Platform = [Environment]::OSVersion.VersionString
    WindowsPowerShell = $PSVersionTable.PSVersion.ToString()
    WpfAvailable = $false
    CodexCli = $null
    CodexVersion = $null
    WidgetRunning = $false
    AccountProbe = 'skipped'
}

try {
    Add-Type -AssemblyName PresentationFramework
    $result.WpfAvailable = $true
} catch {
    $result.WpfError = $_.Exception.Message
}

try {
    $cliPath = Get-CodexCliPath
    $result.CodexCli = $cliPath
    $result.CodexVersion = (& $cliPath --version 2>&1 | Select-Object -First 1).ToString()
} catch {
    $result.CodexError = $_.Exception.Message
}

$runningPath = Join-Path (Get-WidgetDataDirectory) 'running.json'
$result.WidgetRunning = Test-Path -LiteralPath $runningPath -PathType Leaf

if (-not $SkipAccountCheck -and $null -ne $result.CodexCli) {
    $probeScript = Join-Path (Split-Path $PSScriptRoot -Parent) 'tests\test-app-server.ps1'
    try {
        $probe = & $probeScript -AsObject
        $result.AccountProbe = 'ok'
        $result.RemainingPercent = $probe.RemainingPercent
        $result.ResetsAt = $probe.ResetsAt
        $result.PlanType = $probe.PlanType
        $result.PlanLabel = $probe.PlanLabel
    } catch {
        $result.AccountProbe = 'failed'
        $result.AccountError = $_.Exception.Message
    }
}

[pscustomobject]$result
