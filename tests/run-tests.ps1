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

$planTypes = @(
    'free', 'go', 'plus', 'prolite', 'pro', 'team',
    'self_serve_business_prolite', 'self_serve_business_usage_based', 'business',
    'ent26', 'enterprise_cbp_automation', 'enterprise_cbp_usage_based', 'enterprise', 'edu'
)
$planColors = New-Object 'System.Collections.Generic.HashSet[string]'
foreach ($planType in $planTypes) {
    $plan = Get-PlanPresentation -PlanType $planType
    Assert-True ($plan.PlanType -eq $planType) "Plan type should be normalized for $planType"
    Assert-True ($plan.Label.Length -gt 0) "Plan label should exist for $planType"
    Assert-True ($plan.ColorHex -match '^#[0-9A-F]{6}$') "Plan color should be 8-bit RGB for $planType"
    [void]$planColors.Add($plan.ColorHex)
}
Assert-True ($planColors.Count -eq $planTypes.Count) 'Each known plan should have a distinct color'
Assert-True ((Get-PlanPresentation -PlanType 'plus').Label -eq 'Plus') 'Plus label should be friendly'
Assert-True ((Get-PlanPresentation -PlanType 'prolite').Label -eq 'Pro x5') 'Pro Lite should use the requested Pro x5 alias'
Assert-True ((Get-PlanPresentation -PlanType 'pro').Label -eq 'Pro x20') 'Pro should use the requested Pro x20 alias'
$unknownPlan = Get-PlanPresentation -PlanType 'future_plan'
Assert-True ($unknownPlan.Label -eq 'Unknown') 'Unknown plans should use a safe label'
Assert-True ($unknownPlan.ColorHex -eq '#64748B') 'Unknown plans should use a neutral color'

$widgetXaml = [IO.File]::ReadAllText((Join-Path (Split-Path $PSScriptRoot -Parent) 'assets\widget.xaml'), [Text.Encoding]::UTF8)
Assert-True ($widgetXaml -match 'x:Name="PlanBadge" Grid.Row="2"') 'Plan badge should sit below the weekly remaining row'
Assert-True ($widgetXaml -match 'x:Name="PlanRow" Height="0"') 'Optional plan row should start collapsed'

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
      "planType": "pro",
      "primary": { "usedPercent": 80, "windowDurationMins": 10080, "resetsAt": 1787196539 },
      "secondary": null
    }
  }
}
'@ | ConvertFrom-Json

$snapshot = ConvertTo-QuotaSnapshot -RateLimitResponse $fixture -FallbackPlanType 'plus'
Assert-True ([Math]::Abs($snapshot.RemainingPercent - 20.0) -lt 0.0001) 'Prefer codex bucket from rateLimitsByLimitId'
Assert-True ($snapshot.WindowName -eq 'primary') 'Select weekly primary window'
Assert-True ($snapshot.WindowDurationMins -eq 10080.0) 'Weekly duration should be seven days'
Assert-True ($null -ne $snapshot.ResetsAt) 'Reset timestamp should be converted'
Assert-True ($snapshot.PlanType -eq 'pro') 'Bucket plan should take priority over account fallback'
Assert-True ($snapshot.PlanLabel -eq 'Pro x20') 'Snapshot should include the plan presentation'

$fallback = [pscustomobject]@{
    rateLimits = [pscustomobject]@{
        limitId = 'codex'
        primary = [pscustomobject]@{ usedPercent = 40.0; windowDurationMins = 300; resetsAt = 1787196539 }
        secondary = [pscustomobject]@{ usedPercent = 25.25; windowDurationMins = 10080; resetsAt = 1787760821 }
    }
    rateLimitsByLimitId = $null
}
$fallbackSnapshot = ConvertTo-QuotaSnapshot -RateLimitResponse $fallback -FallbackPlanType 'plus'
Assert-True ([Math]::Abs($fallbackSnapshot.RemainingPercent - 74.75) -lt 0.0001) 'Fallback bucket should preserve fractional percent'
Assert-True ($fallbackSnapshot.DisplayPercent -eq 75) 'Display percent should be rounded only for text'
Assert-True ($fallbackSnapshot.WindowName -eq 'secondary') 'Select weekly secondary window'
Assert-True ($fallbackSnapshot.PlanType -eq 'plus') 'Account plan should be used when the bucket omits plan type'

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
