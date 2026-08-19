Set-StrictMode -Version 2.0

function Limit-Number {
    param(
        [Parameter(Mandatory = $true)][double]$Value,
        [Parameter(Mandatory = $true)][double]$Minimum,
        [Parameter(Mandatory = $true)][double]$Maximum
    )

    if ($Value -lt $Minimum) { return $Minimum }
    if ($Value -gt $Maximum) { return $Maximum }
    return $Value
}

function Convert-HslToRgbHex {
    param(
        [Parameter(Mandatory = $true)][double]$Hue,
        [Parameter(Mandatory = $true)][double]$Saturation,
        [Parameter(Mandatory = $true)][double]$Lightness
    )

    $h = (($Hue % 360.0) + 360.0) % 360.0
    $s = Limit-Number -Value $Saturation -Minimum 0.0 -Maximum 1.0
    $l = Limit-Number -Value $Lightness -Minimum 0.0 -Maximum 1.0

    $c = (1.0 - [Math]::Abs((2.0 * $l) - 1.0)) * $s
    $x = $c * (1.0 - [Math]::Abs((($h / 60.0) % 2.0) - 1.0))
    $m = $l - ($c / 2.0)

    $r1 = 0.0
    $g1 = 0.0
    $b1 = 0.0

    if ($h -lt 60.0) {
        $r1 = $c; $g1 = $x
    } elseif ($h -lt 120.0) {
        $r1 = $x; $g1 = $c
    } elseif ($h -lt 180.0) {
        $g1 = $c; $b1 = $x
    } elseif ($h -lt 240.0) {
        $g1 = $x; $b1 = $c
    } elseif ($h -lt 300.0) {
        $r1 = $x; $b1 = $c
    } else {
        $r1 = $c; $b1 = $x
    }

    $r = [int][Math]::Round((Limit-Number -Value ($r1 + $m) -Minimum 0.0 -Maximum 1.0) * 255.0)
    $g = [int][Math]::Round((Limit-Number -Value ($g1 + $m) -Minimum 0.0 -Maximum 1.0) * 255.0)
    $b = [int][Math]::Round((Limit-Number -Value ($b1 + $m) -Minimum 0.0 -Maximum 1.0) * 255.0)

    return ('#{0:X2}{1:X2}{2:X2}' -f $r, $g, $b)
}

function Get-QuotaColorHex {
    param([Parameter(Mandatory = $true)][double]$RemainingPercent)

    $percent = Limit-Number -Value $RemainingPercent -Minimum 0.0 -Maximum 100.0

    if ($percent -le 10.0) {
        $t = $percent / 10.0
        $r = [int][Math]::Round(185.0 + ((239.0 - 185.0) * $t))
        $g = [int][Math]::Round(28.0 + ((68.0 - 28.0) * $t))
        $b = [int][Math]::Round(28.0 + ((68.0 - 28.0) * $t))
        return ('#{0:X2}{1:X2}{2:X2}' -f $r, $g, $b)
    }

    $t = ($percent - 10.0) / 90.0
    $hue = 187.941176 * $t
    $saturation = 0.842365 + ((0.857143 - 0.842365) * $t)
    $lightness = 0.601961 + ((0.533333 - 0.601961) * $t)
    return Convert-HslToRgbHex -Hue $hue -Saturation $saturation -Lightness $lightness
}

function Get-ObjectPropertyValue {
    param(
        [Parameter(Mandatory = $false)]$InputObject,
        [Parameter(Mandatory = $true)][string]$Name
    )

    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) { return $InputObject[$Name] }
        return $null
    }

    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Get-CodexWeeklyWindow {
    param([Parameter(Mandatory = $true)]$RateLimitResponse)

    $bucket = $null
    $byLimitId = Get-ObjectPropertyValue -InputObject $RateLimitResponse -Name 'rateLimitsByLimitId'
    if ($null -ne $byLimitId) {
        $bucket = Get-ObjectPropertyValue -InputObject $byLimitId -Name 'codex'
    }
    if ($null -eq $bucket) {
        $bucket = Get-ObjectPropertyValue -InputObject $RateLimitResponse -Name 'rateLimits'
    }
    if ($null -eq $bucket) {
        throw 'RATE_LIMIT_BUCKET_MISSING'
    }

    $candidates = @()
    foreach ($name in @('primary', 'secondary')) {
        $window = Get-ObjectPropertyValue -InputObject $bucket -Name $name
        if ($null -eq $window) { continue }
        $duration = Get-ObjectPropertyValue -InputObject $window -Name 'windowDurationMins'
        if ($null -eq $duration) { continue }
        $durationValue = [double]$duration
        if ($durationValue -ge 8640.0 -and $durationValue -le 11520.0) {
            $candidates += [pscustomobject]@{
                Name = $name
                Window = $window
                Distance = [Math]::Abs($durationValue - 10080.0)
            }
        }
    }

    if ($candidates.Count -eq 0) {
        throw 'WEEKLY_WINDOW_MISSING'
    }

    $selected = $candidates | Sort-Object -Property Distance | Select-Object -First 1
    return [pscustomobject]@{
        Bucket = $bucket
        WindowName = $selected.Name
        Window = $selected.Window
    }
}

function ConvertTo-QuotaSnapshot {
    param([Parameter(Mandatory = $true)]$RateLimitResponse)

    $selection = Get-CodexWeeklyWindow -RateLimitResponse $RateLimitResponse
    $usedPercentValue = Get-ObjectPropertyValue -InputObject $selection.Window -Name 'usedPercent'
    if ($null -eq $usedPercentValue) {
        throw 'USED_PERCENT_MISSING'
    }

    $usedPercent = Limit-Number -Value ([double]$usedPercentValue) -Minimum 0.0 -Maximum 100.0
    $remainingPercent = Limit-Number -Value (100.0 - $usedPercent) -Minimum 0.0 -Maximum 100.0
    $resetValue = Get-ObjectPropertyValue -InputObject $selection.Window -Name 'resetsAt'
    $resetAt = $null
    if ($null -ne $resetValue) {
        $resetAt = [DateTimeOffset]::FromUnixTimeSeconds([long]$resetValue).LocalDateTime
    }

    return [pscustomobject]@{
        RemainingPercent = $remainingPercent
        DisplayPercent = [int][Math]::Round($remainingPercent, 0, [MidpointRounding]::AwayFromZero)
        UsedPercent = $usedPercent
        ResetsAt = $resetAt
        AccentHex = Get-QuotaColorHex -RemainingPercent $remainingPercent
        WindowName = $selection.WindowName
        WindowDurationMins = [double](Get-ObjectPropertyValue -InputObject $selection.Window -Name 'windowDurationMins')
        UpdatedAt = [DateTime]::Now
    }
}

function Get-WidgetDataDirectory {
    $basePath = $env:LOCALAPPDATA
    if ([string]::IsNullOrWhiteSpace($basePath)) {
        $basePath = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
    }
    return [IO.Path]::Combine($basePath, 'CodexQuotaWidget')
}

function Get-ControlSignalPath {
    param([Parameter(Mandatory = $true)][ValidateSet('show', 'refresh', 'stop')][string]$Signal)
    return [IO.Path]::Combine((Get-WidgetDataDirectory), ($Signal + '.request'))
}

function Send-WidgetControlSignal {
    param([Parameter(Mandatory = $true)][ValidateSet('show', 'refresh', 'stop')][string]$Signal)

    $dataDirectory = Get-WidgetDataDirectory
    [IO.Directory]::CreateDirectory($dataDirectory) | Out-Null
    $path = Get-ControlSignalPath -Signal $Signal
    [IO.File]::WriteAllText($path, [DateTime]::UtcNow.ToString('o'), [Text.Encoding]::ASCII)
    return $path
}

function Get-CodexCliPath {
    $candidates = New-Object System.Collections.Generic.List[string]

    if (-not [string]::IsNullOrWhiteSpace($env:CODEX_CLI_PATH)) {
        $candidates.Add($env:CODEX_CLI_PATH)
    }

    $localBase = [IO.Path]::Combine($env:LOCALAPPDATA, 'OpenAI', 'Codex', 'bin')
    if (Test-Path -LiteralPath $localBase) {
        Get-ChildItem -LiteralPath $localBase -Recurse -Filter 'codex.exe' -File -ErrorAction SilentlyContinue |
            Sort-Object -Property LastWriteTimeUtc -Descending |
            ForEach-Object { $candidates.Add($_.FullName) }
    }

    $command = Get-Command 'codex.exe' -ErrorAction SilentlyContinue
    if ($null -ne $command) {
        $candidates.Add($command.Source)
    }

    foreach ($candidate in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($candidate) -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            return [IO.Path]::GetFullPath($candidate)
        }
    }

    throw 'CODEX_CLI_MISSING'
}

Export-ModuleMember -Function @(
    'Limit-Number',
    'Convert-HslToRgbHex',
    'Get-QuotaColorHex',
    'Get-CodexWeeklyWindow',
    'ConvertTo-QuotaSnapshot',
    'Get-WidgetDataDirectory',
    'Get-ControlSignalPath',
    'Send-WidgetControlSignal',
    'Get-CodexCliPath'
)
