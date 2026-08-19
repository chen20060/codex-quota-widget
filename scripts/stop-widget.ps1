[CmdletBinding()]
param([int]$WaitSeconds = 5)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'QuotaWidget.Core.psm1') -Force

$dataDirectory = Get-WidgetDataDirectory
$runningPath = Join-Path $dataDirectory 'running.json'
$wasRunning = Test-Path -LiteralPath $runningPath -PathType Leaf
$signalPath = Send-WidgetControlSignal -Signal 'stop'

$deadline = [DateTime]::UtcNow.AddSeconds([Math]::Max(0, $WaitSeconds))
while ((Test-Path -LiteralPath $runningPath -PathType Leaf) -and [DateTime]::UtcNow -lt $deadline) {
    Start-Sleep -Milliseconds 100
}

[pscustomobject]@{
    WasRunning = $wasRunning
    Stopped = -not (Test-Path -LiteralPath $runningPath -PathType Leaf)
    SignalPath = $signalPath
}
