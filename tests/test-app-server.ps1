[CmdletBinding()]
param(
    [switch]$AsObject,
    [int]$TimeoutSeconds = 20
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'scripts\QuotaWidget.Core.psm1') -Force

if ($null -eq ('CodexQuotaWidgetProbe.LinePump' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.IO;
using System.Threading.Tasks;

namespace CodexQuotaWidgetProbe {
    public static class LinePump {
        public static void Start(TextReader reader, ConcurrentQueue<string> lines) {
            Task.Factory.StartNew(() => {
                string line;
                while ((line = reader.ReadLine()) != null) {
                    lines.Enqueue(line);
                }
            }, TaskCreationOptions.LongRunning);
        }
    }
}
'@
}

function Send-Message {
    param($Process, $Payload)
    $Process.StandardInput.WriteLine(($Payload | ConvertTo-Json -Compress -Depth 10))
    $Process.StandardInput.Flush()
}

function Wait-Response {
    param($Process, $Queue, [int]$Id, [DateTime]$Deadline)
    while ([DateTime]::UtcNow -lt $Deadline) {
        $line = $null
        while ($Queue.TryDequeue([ref]$line)) {
            if (-not [string]::IsNullOrWhiteSpace($line)) {
                try { $message = $line | ConvertFrom-Json } catch { $message = $null }
                if ($null -ne $message -and $null -ne $message.PSObject.Properties['id'] -and [int]$message.id -eq $Id) {
                    if ($null -ne $message.PSObject.Properties['error']) {
                        throw ('App Server error: ' + ($message.error | ConvertTo-Json -Compress -Depth 5))
                    }
                    return $message
                }
            }
            $line = $null
        }
        if ($Process.HasExited) { throw "App Server exited with code $($Process.ExitCode)" }
        Start-Sleep -Milliseconds 50
    }
    throw "Timed out waiting for App Server response $Id"
}

$cliPath = Get-CodexCliPath
$queue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$startInfo = New-Object Diagnostics.ProcessStartInfo
$startInfo.FileName = $cliPath
$startInfo.Arguments = 'app-server --stdio'
$startInfo.WorkingDirectory = $PSScriptRoot
$startInfo.UseShellExecute = $false
$startInfo.CreateNoWindow = $true
$startInfo.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
$startInfo.RedirectStandardInput = $true
$startInfo.RedirectStandardOutput = $true
$startInfo.RedirectStandardError = $true
$process = New-Object Diagnostics.Process
$process.StartInfo = $startInfo

try {
    if (-not $process.Start()) { throw 'Unable to start App Server' }
    [CodexQuotaWidgetProbe.LinePump]::Start($process.StandardOutput, $queue)
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)

    Send-Message -Process $process -Payload ([ordered]@{
        method = 'initialize'
        id = 1
        params = [ordered]@{
            clientInfo = [ordered]@{ name = 'codex-quota-widget-probe'; title = 'Codex Quota Widget Probe'; version = '0.2.0' }
            capabilities = [ordered]@{ experimentalApi = $false; requestAttestation = $false }
        }
    })
    Wait-Response -Process $process -Queue $queue -Id 1 -Deadline $deadline | Out-Null
    Send-Message -Process $process -Payload ([ordered]@{ method = 'initialized' })
    Send-Message -Process $process -Payload ([ordered]@{ method = 'account/read'; id = 2; params = [ordered]@{ refreshToken = $false } })
    $accountResponse = Wait-Response -Process $process -Queue $queue -Id 2 -Deadline $deadline
    if ($null -eq $accountResponse.result.account) { throw 'NOT_LOGGED_IN' }
    if ($accountResponse.result.account.type -ne 'chatgpt') { throw 'CHATGPT_ACCOUNT_REQUIRED' }
    $accountPlanType = [string]$accountResponse.result.account.planType

    Send-Message -Process $process -Payload ([ordered]@{ method = 'account/rateLimits/read'; id = 3 })
    $rateResponse = Wait-Response -Process $process -Queue $queue -Id 3 -Deadline $deadline
    $snapshot = ConvertTo-QuotaSnapshot -RateLimitResponse $rateResponse.result -FallbackPlanType $accountPlanType
    $output = [pscustomobject]@{
        Status = 'passed'
        RemainingPercent = $snapshot.RemainingPercent
        DisplayPercent = $snapshot.DisplayPercent
        WindowDurationMins = $snapshot.WindowDurationMins
        ResetsAt = $snapshot.ResetsAt
        AccentHex = $snapshot.AccentHex
        PlanType = $snapshot.PlanType
        PlanLabel = $snapshot.PlanLabel
        PlanColorHex = $snapshot.PlanColorHex
    }
    if ($AsObject) { return $output }
    $output | Format-List
} finally {
    try { $process.StandardInput.Close() } catch {}
    try {
        if (-not $process.HasExited -and -not $process.WaitForExit(2000)) {
            $process.Kill()
            $process.WaitForExit(1000) | Out-Null
        }
    } catch {}
    try { $process.Dispose() } catch {}
}
