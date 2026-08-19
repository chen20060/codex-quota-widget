[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'QuotaWidget.Core.psm1') -Force

$path = Send-WidgetControlSignal -Signal 'refresh'
[pscustomobject]@{
    Requested = $true
    SignalPath = $path
}
