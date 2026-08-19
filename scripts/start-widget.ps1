[CmdletBinding()]
param(
    [switch]$ShowIfRunning,
    [switch]$PassThru
)

$ErrorActionPreference = 'Stop'
$modulePath = Join-Path $PSScriptRoot 'QuotaWidget.Core.psm1'
Import-Module $modulePath -Force

$dataDirectory = Get-WidgetDataDirectory
[IO.Directory]::CreateDirectory($dataDirectory) | Out-Null

$stopSignal = Get-ControlSignalPath -Signal 'stop'
if (Test-Path -LiteralPath $stopSignal -PathType Leaf) {
    Remove-Item -LiteralPath $stopSignal -Force
}

if ($ShowIfRunning) {
    Send-WidgetControlSignal -Signal 'show' | Out-Null
}

$widgetPath = Join-Path $PSScriptRoot 'widget.ps1'
if (-not (Test-Path -LiteralPath $widgetPath -PathType Leaf)) {
    throw "Widget host not found: $widgetPath"
}

$windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path -LiteralPath $windowsPowerShell -PathType Leaf)) {
    throw "Windows PowerShell not found: $windowsPowerShell"
}

$argumentLine = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "{0}"' -f $widgetPath.Replace('"', '\"')
$process = Start-Process -FilePath $windowsPowerShell -ArgumentList $argumentLine -WindowStyle Hidden -PassThru

if ($PassThru) {
    [pscustomobject]@{
        Started = $true
        ProcessId = $process.Id
        WidgetPath = $widgetPath
    }
}
