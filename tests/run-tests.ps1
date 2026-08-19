[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'scripts\QuotaWidget.Core.psm1') -Force

$script:Passed = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "Assertion failed: $Message" }
    $script:Passed++
}

function Convert-HexToChannels {
    param([string]$Hex)
    return @(
        [Convert]::ToInt32($Hex.Substring(1, 2), 16),
        [Convert]::ToInt32($Hex.Substring(3, 2), 16),
        [Convert]::ToInt32($Hex.Substring(5, 2), 16)
    )
}

Assert-True ((Get-QuotaColorHex -RemainingPercent 0.0) -eq '#B91C1C') '0 percent should use deep red'
Assert-True ((Get-QuotaColorHex -RemainingPercent 10.0) -eq '#EF4444') '10 percent should use alert red'
Assert-True ((Get-QuotaColorHex -RemainingPercent 100.0) -eq '#22D3EE') '100 percent should use cyan'

foreach ($percent in @(0.0, 5.0, 10.0)) {
    $channels = Convert-HexToChannels -Hex (Get-QuotaColorHex -RemainingPercent $percent)
    Assert-True ($channels[0] -gt ($channels[1] * 2)) "$percent percent should remain red"
    Assert-True ($channels[0] -gt ($channels[2] * 2)) "$percent percent should remain red"
}

$previous = Convert-HexToChannels -Hex (Get-QuotaColorHex -RemainingPercent 0.0)
$distinctColors = New-Object 'System.Collections.Generic.HashSet[string]'
[void]$distinctColors.Add((Get-QuotaColorHex -RemainingPercent 0.0))
$largestStep = 0
for ($index = 1; $index -le 1000; $index++) {
    $percent = $index / 10.0
    $hex = Get-QuotaColorHex -RemainingPercent $percent
    Assert-True ($hex -match '^#[0-9A-F]{6}$') "Color format at $percent"
    [void]$distinctColors.Add($hex)
    $channels = Convert-HexToChannels -Hex $hex
    for ($channel = 0; $channel -lt 3; $channel++) {
        $step = [Math]::Abs($channels[$channel] - $previous[$channel])
        if ($step -gt $largestStep) { $largestStep = $step }
    }
    $previous = $channels
}
Assert-True ($largestStep -le 3) "Color transition should be seamless; largest channel step was $largestStep"
Assert-True ($distinctColors.Count -gt 300) "Gradient should contain hundreds of distinct colors; got $($distinctColors.Count)"

$fixture = @'
{
  "rateLimits": {
    "limitId": "codex",
    "primary": { "usedPercent": 40, "windowDurationMins": 300, "resetsAt": 1787196539 },
    "secondary": { "usedPercent": 25.25, "windowDurationMins": 10080, "resetsAt": 1787760821 }
  },
  "rateLimitsByLimitId": {
    "codex": {
      "limitId": "codex",
      "primary": { "usedPercent": 80, "windowDurationMins": 10080, "resetsAt": 1787196539 },
      "secondary": null
    }
  }
}
'@ | ConvertFrom-Json

$snapshot = ConvertTo-QuotaSnapshot -RateLimitResponse $fixture
Assert-True ([Math]::Abs($snapshot.RemainingPercent - 20.0) -lt 0.0001) 'Prefer codex bucket from rateLimitsByLimitId'
Assert-True ($snapshot.WindowName -eq 'primary') 'Select weekly primary window'
Assert-True ($snapshot.WindowDurationMins -eq 10080.0) 'Weekly duration should be seven days'
Assert-True ($null -ne $snapshot.ResetsAt) 'Reset timestamp should be converted'

$fallback = [pscustomobject]@{
    rateLimits = [pscustomobject]@{
        limitId = 'codex'
        primary = [pscustomobject]@{ usedPercent = 40.0; windowDurationMins = 300; resetsAt = 1787196539 }
        secondary = [pscustomobject]@{ usedPercent = 25.25; windowDurationMins = 10080; resetsAt = 1787760821 }
    }
    rateLimitsByLimitId = $null
}
$fallbackSnapshot = ConvertTo-QuotaSnapshot -RateLimitResponse $fallback
Assert-True ([Math]::Abs($fallbackSnapshot.RemainingPercent - 74.75) -lt 0.0001) 'Fallback bucket should preserve fractional percent'
Assert-True ($fallbackSnapshot.DisplayPercent -eq 75) 'Display percent should be rounded only for text'
Assert-True ($fallbackSnapshot.WindowName -eq 'secondary') 'Select weekly secondary window'

$missingWindowFailed = $false
try {
    ConvertTo-QuotaSnapshot -RateLimitResponse ([pscustomobject]@{
        rateLimits = [pscustomobject]@{
            primary = [pscustomobject]@{ usedPercent = 10; windowDurationMins = 300; resetsAt = 1787196539 }
            secondary = $null
        }
        rateLimitsByLimitId = $null
    }) | Out-Null
} catch {
    $missingWindowFailed = $_.Exception.Message -eq 'WEEKLY_WINDOW_MISSING'
}
Assert-True $missingWindowFailed 'Missing weekly window should fail explicitly'

[pscustomobject]@{
    PassedAssertions = $script:Passed
    DistinctColors = $distinctColors.Count
    LargestChannelStep = $largestStep
    Status = 'passed'
}
