[CmdletBinding()]
param(
    [Nullable[double]]$PreviewPercent,
    [string]$PreviewPlanType = 'plus',
    [switch]$PreviewHidePlan,
    [string]$CapturePath,
    [switch]$ExitAfterCapture,
    [switch]$PreviewOffline
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

Import-Module (Join-Path $PSScriptRoot 'QuotaWidget.Core.psm1') -Force

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if ($null -eq ('CodexQuotaWidgetRuntime.LinePump' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Tasks;

namespace CodexQuotaWidgetRuntime {
    public static class LinePump {
        public static void Start(TextReader reader, ConcurrentQueue<string> lines, ConcurrentQueue<string> errors) {
            Task.Factory.StartNew(() => {
                try {
                    string line;
                    while ((line = reader.ReadLine()) != null) {
                        lines.Enqueue(line);
                    }
                } catch (Exception ex) {
                    errors.Enqueue(ex.Message);
                }
            }, TaskCreationOptions.LongRunning);
        }
    }

    public static class NativeMethods {
        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool DestroyIcon(IntPtr handle);
    }
}
'@
}

$createdNew = $false
$script:InstanceMutex = New-Object System.Threading.Mutex($true, 'Local\CodexQuotaWidget.Singleton.v1', [ref]$createdNew)
if (-not $createdNew) {
    $script:InstanceMutex.Dispose()
    exit 0
}

$script:IsShuttingDown = $false
$script:AppServerProcess = $null
$script:StdoutQueue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$script:StderrQueue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$script:PendingRequests = @{}
$script:NextRequestId = 1
$script:Initialized = $false
$script:ChatGptAccount = $false
$script:RateRequestPending = $false
$script:RateRequestStartedAt = [DateTime]::MinValue
$script:NextRefreshAt = [DateTime]::UtcNow
$script:NotificationRefreshAt = [DateTime]::MaxValue
$script:NextReconnectAt = [DateTime]::UtcNow
$script:ReconnectAttempt = 0
$script:LastSnapshot = $null
$script:LastFailure = $null
$script:AccountPlanType = 'unknown'
$script:ShowPlan = $true

$script:DataDirectory = Get-WidgetDataDirectory
[IO.Directory]::CreateDirectory($script:DataDirectory) | Out-Null
$script:SettingsPath = Join-Path $script:DataDirectory 'settings.json'
$script:RunningPath = Join-Path $script:DataDirectory 'running.json'

$stringsPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'assets\strings.zh-CN.json'
$stringsText = [IO.File]::ReadAllText($stringsPath, [Text.Encoding]::UTF8)
$script:Strings = $stringsText | ConvertFrom-Json

$xamlPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'assets\widget.xaml'
$xamlText = [IO.File]::ReadAllText($xamlPath, [Text.Encoding]::UTF8)
$xmlDocument = New-Object System.Xml.XmlDocument
$xmlDocument.PreserveWhitespace = $true
$xmlDocument.LoadXml($xamlText)
$xmlReader = New-Object System.Xml.XmlNodeReader($xmlDocument)
$script:Window = [Windows.Markup.XamlReader]::Load($xmlReader)

$script:StatusDot = $script:Window.FindName('StatusDot')
$script:UpdatedText = $script:Window.FindName('UpdatedText')
$script:PlanBadge = $script:Window.FindName('PlanBadge')
$script:PlanText = $script:Window.FindName('PlanText')
$script:PlanAccentDot = $script:Window.FindName('PlanAccentDot')
$script:PlanRow = $script:Window.FindName('PlanRow')
$script:PercentText = $script:Window.FindName('PercentText')
$script:PercentSymbol = $script:Window.FindName('PercentSymbol')
$script:RemainingLabel = $script:Window.FindName('RemainingLabel')
$script:StatusMessageText = $script:Window.FindName('StatusMessageText')
$script:GaugeTrack = $script:Window.FindName('GaugeTrack')
$script:GaugeProgress = $script:Window.FindName('GaugeProgress')
$script:GaugeStartDot = $script:Window.FindName('GaugeStartDot')
$script:GaugeEndDot = $script:Window.FindName('GaugeEndDot')
$script:ResetText = $script:Window.FindName('ResetText')

function Get-MediaBrush {
    param([Parameter(Mandatory = $true)][string]$Hex)
    return New-Object Windows.Media.SolidColorBrush ([Windows.Media.ColorConverter]::ConvertFromString($Hex))
}

function New-GaugeGeometry {
    param([Parameter(Mandatory = $true)][double]$Fraction)

    $fractionValue = Limit-Number -Value $Fraction -Minimum 0.0 -Maximum 1.0
    $start = New-Object Windows.Point(15.0, 18.0)
    $control = New-Object Windows.Point(115.0, 94.0)
    $finish = New-Object Windows.Point(215.0, 18.0)
    $figure = New-Object Windows.Media.PathFigure
    $figure.StartPoint = $start
    $figure.IsClosed = $false
    $figure.IsFilled = $false
    $segment = New-Object Windows.Media.PolyLineSegment

    if ($fractionValue -gt 0.0) {
        $steps = [Math]::Max(1, [int][Math]::Ceiling(100.0 * $fractionValue))
        for ($index = 1; $index -le $steps; $index++) {
            $t = $fractionValue * ($index / [double]$steps)
            $oneMinusT = 1.0 - $t
            $x = ($oneMinusT * $oneMinusT * $start.X) + (2.0 * $oneMinusT * $t * $control.X) + ($t * $t * $finish.X)
            $y = ($oneMinusT * $oneMinusT * $start.Y) + (2.0 * $oneMinusT * $t * $control.Y) + ($t * $t * $finish.Y)
            $segment.Points.Add((New-Object Windows.Point($x, $y)))
        }
    }

    $figure.Segments.Add($segment)
    $geometry = New-Object Windows.Media.PathGeometry
    $geometry.Figures.Add($figure)
    return $geometry
}

function Get-GaugePoint {
    param([Parameter(Mandatory = $true)][double]$Fraction)

    $t = Limit-Number -Value $Fraction -Minimum 0.0 -Maximum 1.0
    $oneMinusT = 1.0 - $t
    return New-Object Windows.Point(
        (($oneMinusT * $oneMinusT * 15.0) + (2.0 * $oneMinusT * $t * 115.0) + ($t * $t * 215.0)),
        (($oneMinusT * $oneMinusT * 18.0) + (2.0 * $oneMinusT * $t * 94.0) + ($t * $t * 18.0))
    )
}

function Set-GaugeValue {
    param(
        [Parameter(Mandatory = $true)][double]$RemainingPercent,
        [Parameter(Mandatory = $true)][string]$AccentHex
    )

    $fraction = (Limit-Number -Value $RemainingPercent -Minimum 0.0 -Maximum 100.0) / 100.0
    $brush = Get-MediaBrush -Hex $AccentHex
    $script:GaugeProgress.Data = New-GaugeGeometry -Fraction $fraction
    $script:GaugeProgress.Stroke = $brush
    $script:GaugeStartDot.Fill = $brush
    $script:GaugeEndDot.Fill = $brush

    $startPoint = Get-GaugePoint -Fraction 0.0
    $endPoint = Get-GaugePoint -Fraction $fraction
    [Windows.Controls.Canvas]::SetLeft($script:GaugeStartDot, $startPoint.X - 5.5)
    [Windows.Controls.Canvas]::SetTop($script:GaugeStartDot, $startPoint.Y - 5.5)
    [Windows.Controls.Canvas]::SetLeft($script:GaugeEndDot, $endPoint.X - 5.5)
    [Windows.Controls.Canvas]::SetTop($script:GaugeEndDot, $endPoint.Y - 5.5)
}

$script:GaugeTrack.Data = New-GaugeGeometry -Fraction 1.0
Set-GaugeValue -RemainingPercent 0.0 -AccentHex '#64748B'

function Get-ResetLabel {
    param([Parameter(Mandatory = $false)]$ResetAt)

    if ($null -eq $ResetAt) { return '--' }
    $weekday = $script:Strings.weekdays[[int]$ResetAt.DayOfWeek]
    return ($script:Strings.resetFormat -f $weekday, $ResetAt.ToString('HH:mm'))
}

function Update-TrayText {
    param([Parameter(Mandatory = $true)][string]$Text)
    if ($null -eq $script:NotifyIcon) { return }
    if ($Text.Length -gt 63) { $Text = $Text.Substring(0, 63) }
    $script:NotifyIcon.Text = $Text
}

function Update-PlanBadge {
    param([Parameter(Mandatory = $false)][string]$PlanType)

    if (-not $script:ShowPlan) {
        $script:PlanBadge.Visibility = [Windows.Visibility]::Collapsed
        $script:PlanRow.Height = New-Object Windows.GridLength(0.0)
        $script:Window.Height = 332.0
        return
    }

    $plan = Get-PlanPresentation -PlanType $PlanType
    $colorBrush = Get-MediaBrush -Hex $plan.ColorHex
    $backgroundBrush = Get-MediaBrush -Hex ('#33' + $plan.ColorHex.Substring(1))
    $script:PlanText.Text = $plan.Label
    $script:PlanText.Foreground = $colorBrush
    $script:PlanAccentDot.Fill = $colorBrush
    $script:PlanBadge.Background = $backgroundBrush
    $script:PlanBadge.ToolTip = $plan.PlanType
    $script:PlanRow.Height = New-Object Windows.GridLength(28.0)
    $script:Window.Height = 360.0
    $maximumTop = [Windows.SystemParameters]::VirtualScreenTop + [Windows.SystemParameters]::VirtualScreenHeight - $script:Window.Height
    if ($script:Window.Top -gt $maximumTop) { $script:Window.Top = $maximumTop }
    $script:PlanBadge.Visibility = [Windows.Visibility]::Visible
}

function Show-QuotaSnapshot {
    param([Parameter(Mandatory = $true)]$Snapshot)

    $script:LastSnapshot = $Snapshot
    $script:LastFailure = $null
    $accentBrush = Get-MediaBrush -Hex $Snapshot.AccentHex
    $script:PercentText.Text = [string]$Snapshot.DisplayPercent
    $script:PercentText.Foreground = $accentBrush
    $script:PercentSymbol.Text = '%'
    $script:PercentSymbol.Foreground = $accentBrush
    $script:StatusDot.Fill = $accentBrush
    Update-PlanBadge -PlanType $Snapshot.PlanType
    $script:UpdatedText.Text = $script:Strings.updatedFormat -f $Snapshot.UpdatedAt.ToString('HH:mm')
    $script:RemainingLabel.Text = $script:Strings.weeklyRemaining
    $script:StatusMessageText.Text = ''
    $script:ResetText.Text = Get-ResetLabel -ResetAt $Snapshot.ResetsAt
    Set-GaugeValue -RemainingPercent $Snapshot.RemainingPercent -AccentHex $Snapshot.AccentHex
    Update-TrayText -Text ($script:Strings.trayTitle + ': ' + $Snapshot.DisplayPercent + '%')
}

function Show-OfflineState {
    param([Parameter(Mandatory = $true)][string]$Message)

    $script:LastFailure = $Message
    $script:StatusDot.Fill = Get-MediaBrush -Hex '#64748B'
    if ($null -ne $script:LastSnapshot) {
        $script:UpdatedText.Text = $script:Strings.offlineFormat -f $script:LastSnapshot.UpdatedAt.ToString('HH:mm')
        $script:StatusMessageText.Text = $Message
        Update-TrayText -Text ($script:Strings.trayTitle + ': ' + $script:Strings.offline)
        return
    }

    $muted = Get-MediaBrush -Hex '#94A3B8'
    $script:UpdatedText.Text = $script:Strings.offline
    $script:PercentText.Text = '--'
    $script:PercentText.Foreground = $muted
    $script:PercentSymbol.Text = ''
    $script:PercentSymbol.Foreground = $muted
    $script:RemainingLabel.Text = $Message
    $script:StatusMessageText.Text = ''
    $script:ResetText.Text = '--'
    Set-GaugeValue -RemainingPercent 0.0 -AccentHex '#64748B'
    Update-TrayText -Text ($script:Strings.trayTitle + ': ' + $Message)
}

function Get-LocalizedFailure {
    param([Parameter(Mandatory = $true)][string]$Code)
    switch ($Code) {
        'CODEX_CLI_MISSING' { return $script:Strings.cliMissing }
        'NOT_LOGGED_IN' { return $script:Strings.notLoggedIn }
        'API_KEY_UNSUPPORTED' { return $script:Strings.apiKeyUnsupported }
        'BEDROCK_UNSUPPORTED' { return $script:Strings.bedrockUnsupported }
        'WEEKLY_WINDOW_MISSING' { return $script:Strings.weeklyWindowMissing }
        default { return $script:Strings.readFailed }
    }
}

function Read-Settings {
    if (-not (Test-Path -LiteralPath $script:SettingsPath -PathType Leaf)) { return $null }
    try {
        $text = [IO.File]::ReadAllText($script:SettingsPath, [Text.Encoding]::UTF8)
        return $text | ConvertFrom-Json
    } catch {
        return $null
    }
}

function Test-ObjectProperty {
    param($InputObject, [string]$Name)
    return ($null -ne $InputObject -and $null -ne $InputObject.PSObject.Properties[$Name])
}

function Restore-WindowSettings {
    $settings = Read-Settings
    $defaultLeft = [Windows.SystemParameters]::WorkArea.Right - $script:Window.Width - 24.0
    $defaultTop = [Windows.SystemParameters]::WorkArea.Top + 24.0
    $left = $defaultLeft
    $top = $defaultTop

    if (Test-ObjectProperty -InputObject $settings -Name 'Left') { $left = [double]$settings.Left }
    if (Test-ObjectProperty -InputObject $settings -Name 'Top') { $top = [double]$settings.Top }
    if (Test-ObjectProperty -InputObject $settings -Name 'Topmost') { $script:Window.Topmost = [bool]$settings.Topmost }
    if (Test-ObjectProperty -InputObject $settings -Name 'ShowPlan') { $script:ShowPlan = [bool]$settings.ShowPlan }

    $minimumLeft = [Windows.SystemParameters]::VirtualScreenLeft
    $minimumTop = [Windows.SystemParameters]::VirtualScreenTop
    $maximumLeft = $minimumLeft + [Windows.SystemParameters]::VirtualScreenWidth - $script:Window.Width
    $maximumTop = $minimumTop + [Windows.SystemParameters]::VirtualScreenHeight - $script:Window.Height
    $script:Window.Left = Limit-Number -Value $left -Minimum $minimumLeft -Maximum $maximumLeft
    $script:Window.Top = Limit-Number -Value $top -Minimum $minimumTop -Maximum $maximumTop
}

function Save-WindowSettings {
    try {
        $settings = [ordered]@{
            Left = [Math]::Round($script:Window.Left, 2)
            Top = [Math]::Round($script:Window.Top, 2)
            Topmost = [bool]$script:Window.Topmost
            ShowPlan = [bool]$script:ShowPlan
        }
        $json = $settings | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($script:SettingsPath, $json, (New-Object Text.UTF8Encoding($false)))
    } catch {
    }
}

Restore-WindowSettings

function New-TrayIconImage {
    $bitmap = New-Object Drawing.Bitmap(32, 32)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    $graphics.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $graphics.Clear([Drawing.Color]::Transparent)
    $background = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(15, 27, 51))
    $accentPen = New-Object Drawing.Pen ([Drawing.Color]::FromArgb(34, 211, 238), 4.0)
    $accentPen.StartCap = [Drawing.Drawing2D.LineCap]::Round
    $accentPen.EndCap = [Drawing.Drawing2D.LineCap]::Round
    $graphics.FillEllipse($background, 1, 1, 30, 30)
    $graphics.DrawArc($accentPen, 6, 8, 20, 17, 25, 130)
    $handle = $bitmap.GetHicon()
    $icon = [Drawing.Icon]::FromHandle($handle).Clone()
    [CodexQuotaWidgetRuntime.NativeMethods]::DestroyIcon($handle) | Out-Null
    $accentPen.Dispose()
    $background.Dispose()
    $graphics.Dispose()
    $bitmap.Dispose()
    return $icon
}

$script:NotifyIcon = New-Object Windows.Forms.NotifyIcon
$script:NotifyIcon.Icon = New-TrayIconImage
$script:NotifyIcon.Text = $script:Strings.trayTitle
$script:NotifyIcon.Visible = $true

$trayMenu = New-Object Windows.Forms.ContextMenuStrip
$showMenuItem = $trayMenu.Items.Add($script:Strings.show)
$refreshMenuItem = $trayMenu.Items.Add($script:Strings.refresh)
$showPlanMenuItem = $trayMenu.Items.Add($script:Strings.showPlan)
$showPlanMenuItem.CheckOnClick = $true
$showPlanMenuItem.Checked = $script:ShowPlan
$topmostMenuItem = $trayMenu.Items.Add($script:Strings.topmost)
$topmostMenuItem.CheckOnClick = $true
$topmostMenuItem.Checked = $script:Window.Topmost
[void]$trayMenu.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
$exitMenuItem = $trayMenu.Items.Add($script:Strings.exit)
$script:NotifyIcon.ContextMenuStrip = $trayMenu

function Show-WidgetWindow {
    if ($script:Window.WindowState -eq [Windows.WindowState]::Minimized) {
        $script:Window.WindowState = [Windows.WindowState]::Normal
    }
    $script:Window.Show()
    $script:Window.Activate() | Out-Null
}

$showMenuItem.add_Click({ Show-WidgetWindow })
$script:NotifyIcon.add_DoubleClick({ Show-WidgetWindow })
$showPlanMenuItem.add_Click({
    $script:ShowPlan = $showPlanMenuItem.Checked
    $planType = if ($null -ne $script:LastSnapshot) { $script:LastSnapshot.PlanType } else { $script:AccountPlanType }
    Update-PlanBadge -PlanType $planType
    Save-WindowSettings
})
$topmostMenuItem.add_Click({
    $script:Window.Topmost = $topmostMenuItem.Checked
    Save-WindowSettings
})

function New-RequestId {
    $id = $script:NextRequestId
    $script:NextRequestId++
    return $id
}

function Write-AppServerMessage {
    param([Parameter(Mandatory = $true)]$Message)
    if ($null -eq $script:AppServerProcess -or $script:AppServerProcess.HasExited) {
        throw 'APP_SERVER_NOT_RUNNING'
    }
    $json = $Message | ConvertTo-Json -Compress -Depth 12
    $script:AppServerProcess.StandardInput.WriteLine($json)
    $script:AppServerProcess.StandardInput.Flush()
}

function Send-AppServerRequest {
    param(
        [Parameter(Mandatory = $true)][string]$Method,
        [Parameter(Mandatory = $false)]$Params,
        [Parameter(Mandatory = $true)][string]$Kind
    )

    $id = New-RequestId
    $request = [ordered]@{ method = $Method; id = $id }
    if ($null -ne $Params) { $request.params = $Params }
    $script:PendingRequests[[string]$id] = $Kind
    Write-AppServerMessage -Message $request
    return $id
}

function Stop-AppServer {
    if ($null -eq $script:AppServerProcess) { return }
    try { $script:AppServerProcess.StandardInput.Close() } catch {}
    try {
        if (-not $script:AppServerProcess.HasExited -and -not $script:AppServerProcess.WaitForExit(2000)) {
            $script:AppServerProcess.Kill()
            $script:AppServerProcess.WaitForExit(1000) | Out-Null
        }
    } catch {}
    try { $script:AppServerProcess.Dispose() } catch {}
    $script:AppServerProcess = $null
    $script:Initialized = $false
    $script:ChatGptAccount = $false
    $script:RateRequestPending = $false
    $script:PendingRequests.Clear()
}

function Schedule-Reconnect {
    param([Parameter(Mandatory = $true)][string]$FailureCode)

    Stop-AppServer
    $message = Get-LocalizedFailure -Code $FailureCode
    Show-OfflineState -Message $message
    $delays = @(5, 15, 30, 60, 120, 300)
    $index = [Math]::Min($script:ReconnectAttempt, $delays.Count - 1)
    $script:NextReconnectAt = [DateTime]::UtcNow.AddSeconds($delays[$index])
    $script:ReconnectAttempt++
}

function Start-AppServer {
    if ($null -ne $script:AppServerProcess -and -not $script:AppServerProcess.HasExited) { return }

    try {
        $cliPath = Get-CodexCliPath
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

        $script:StdoutQueue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
        $script:StderrQueue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
        $process = New-Object Diagnostics.Process
        $process.StartInfo = $startInfo
        if (-not $process.Start()) { throw 'APP_SERVER_START_FAILED' }
        $script:AppServerProcess = $process
        [CodexQuotaWidgetRuntime.LinePump]::Start($process.StandardOutput, $script:StdoutQueue, $script:StderrQueue)
        [CodexQuotaWidgetRuntime.LinePump]::Start($process.StandardError, $script:StderrQueue, $script:StderrQueue)

        $script:Initialized = $false
        $script:ChatGptAccount = $false
        $script:PendingRequests.Clear()
        $initializeParams = [ordered]@{
            clientInfo = [ordered]@{
                name = 'codex-quota-widget'
                title = 'Codex Quota Widget'
                version = '0.2.0'
            }
            capabilities = [ordered]@{
                experimentalApi = $false
                requestAttestation = $false
            }
        }
        Send-AppServerRequest -Method 'initialize' -Params $initializeParams -Kind 'initialize' | Out-Null
    } catch {
        $code = if ($_.Exception.Message -eq 'CODEX_CLI_MISSING') { 'CODEX_CLI_MISSING' } else { 'READ_FAILED' }
        Schedule-Reconnect -FailureCode $code
    }
}

function Request-AccountState {
    if (-not $script:Initialized) { return }
    Send-AppServerRequest -Method 'account/read' -Params ([ordered]@{ refreshToken = $false }) -Kind 'account' | Out-Null
}

function Request-RateLimits {
    if (-not $script:Initialized -or -not $script:ChatGptAccount -or $script:RateRequestPending) { return }
    $script:RateRequestPending = $true
    $script:RateRequestStartedAt = [DateTime]::UtcNow
    Send-AppServerRequest -Method 'account/rateLimits/read' -Params $null -Kind 'rateLimits' | Out-Null
}

function Handle-AppServerResponse {
    param([Parameter(Mandatory = $true)]$Message)

    $idKey = [string]$Message.id
    if (-not $script:PendingRequests.ContainsKey($idKey)) { return }
    $kind = $script:PendingRequests[$idKey]
    $script:PendingRequests.Remove($idKey)

    if (Test-ObjectProperty -InputObject $Message -Name 'error') {
        if ($kind -eq 'rateLimits') { $script:RateRequestPending = $false }
        Schedule-Reconnect -FailureCode 'READ_FAILED'
        return
    }

    switch ($kind) {
        'initialize' {
            $script:Initialized = $true
            Write-AppServerMessage -Message ([ordered]@{ method = 'initialized' })
            Request-AccountState
        }
        'account' {
            $account = $Message.result.account
            if ($null -eq $account) {
                Schedule-Reconnect -FailureCode 'NOT_LOGGED_IN'
                return
            }
            switch ([string]$account.type) {
                'chatgpt' {
                    $script:ChatGptAccount = $true
                    $script:AccountPlanType = if (Test-ObjectProperty -InputObject $account -Name 'planType') { [string]$account.planType } else { 'unknown' }
                    Update-PlanBadge -PlanType $script:AccountPlanType
                    Request-RateLimits
                }
                'apiKey' { Schedule-Reconnect -FailureCode 'API_KEY_UNSUPPORTED' }
                default { Schedule-Reconnect -FailureCode 'BEDROCK_UNSUPPORTED' }
            }
        }
        'rateLimits' {
            $script:RateRequestPending = $false
            try {
                $snapshot = ConvertTo-QuotaSnapshot -RateLimitResponse $Message.result -FallbackPlanType $script:AccountPlanType
                Show-QuotaSnapshot -Snapshot $snapshot
                $script:ReconnectAttempt = 0
                $script:NextRefreshAt = [DateTime]::UtcNow.AddSeconds(60)
            } catch {
                $code = if ($_.Exception.Message -eq 'WEEKLY_WINDOW_MISSING') { 'WEEKLY_WINDOW_MISSING' } else { 'READ_FAILED' }
                Schedule-Reconnect -FailureCode $code
            }
        }
    }
}

function Handle-AppServerLine {
    param([Parameter(Mandatory = $true)][string]$Line)
    if ([string]::IsNullOrWhiteSpace($Line)) { return }
    try { $message = $Line | ConvertFrom-Json } catch { return }

    if (Test-ObjectProperty -InputObject $message -Name 'id') {
        Handle-AppServerResponse -Message $message
        return
    }

    if (Test-ObjectProperty -InputObject $message -Name 'method') {
        if ($message.method -eq 'account/rateLimits/updated') {
            $script:NotificationRefreshAt = [DateTime]::UtcNow.AddMilliseconds(400)
        } elseif ($message.method -eq 'account/updated') {
            $script:ChatGptAccount = $false
            Request-AccountState
        }
    }
}

function Save-WindowPng {
    param([Parameter(Mandatory = $true)][string]$Path)
    $fullPath = [IO.Path]::GetFullPath($Path)
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($fullPath)) | Out-Null
    $width = [Math]::Max(1, [int][Math]::Ceiling($script:Window.ActualWidth))
    $height = [Math]::Max(1, [int][Math]::Ceiling($script:Window.ActualHeight))
    $bitmap = New-Object Windows.Media.Imaging.RenderTargetBitmap($width, $height, 96.0, 96.0, [Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($script:Window)
    $encoder = New-Object Windows.Media.Imaging.PngBitmapEncoder
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream = [IO.File]::Open($fullPath, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $encoder.Save($stream) } finally { $stream.Dispose() }
}

function Remove-ControlSignal {
    param([Parameter(Mandatory = $true)][string]$Signal)
    $path = Get-ControlSignalPath -Signal $Signal
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        Remove-Item -LiteralPath $path -Force
        return $true
    }
    return $false
}

function Close-Widget {
    if (-not $script:IsShuttingDown) { $script:Window.Close() }
}

$refreshMenuItem.add_Click({ Request-RateLimits })
$exitMenuItem.add_Click({ Close-Widget })

$script:Window.add_MouseLeftButtonDown({
    param($sender, $eventArgs)
    if ($eventArgs.ChangedButton -eq [Windows.Input.MouseButton]::Left) {
        try { $script:Window.DragMove() } catch {}
        Save-WindowSettings
    }
})
$script:Window.add_MouseRightButtonUp({
    $trayMenu.Show([Windows.Forms.Cursor]::Position)
})

$script:LineTimer = New-Object Windows.Threading.DispatcherTimer
$script:LineTimer.Interval = [TimeSpan]::FromMilliseconds(200)
$script:LineTimer.add_Tick({
    $line = $null
    while ($script:StdoutQueue.TryDequeue([ref]$line)) {
        Handle-AppServerLine -Line $line
        $line = $null
    }
    $errorLine = $null
    while ($script:StderrQueue.TryDequeue([ref]$errorLine)) {
        $errorLine = $null
    }
})

$script:ControlTimer = New-Object Windows.Threading.DispatcherTimer
$script:ControlTimer.Interval = [TimeSpan]::FromSeconds(1)
$script:ControlTimer.add_Tick({
    if (Remove-ControlSignal -Signal 'stop') {
        Close-Widget
        return
    }
    if (Remove-ControlSignal -Signal 'show') { Show-WidgetWindow }
    if (Remove-ControlSignal -Signal 'refresh') { Request-RateLimits }

    if ($null -ne $script:AppServerProcess -and $script:AppServerProcess.HasExited) {
        Schedule-Reconnect -FailureCode 'READ_FAILED'
    }

    if ($script:RateRequestPending -and ([DateTime]::UtcNow - $script:RateRequestStartedAt).TotalSeconds -gt 20.0) {
        $script:RateRequestPending = $false
        Schedule-Reconnect -FailureCode 'READ_FAILED'
    }

    if ($null -eq $script:AppServerProcess -and [DateTime]::UtcNow -ge $script:NextReconnectAt) {
        Start-AppServer
    } elseif ($script:Initialized -and $script:ChatGptAccount -and -not $script:RateRequestPending) {
        if ([DateTime]::UtcNow -ge $script:NotificationRefreshAt) {
            $script:NotificationRefreshAt = [DateTime]::MaxValue
            Request-RateLimits
        } elseif ([DateTime]::UtcNow -ge $script:NextRefreshAt) {
            Request-RateLimits
        }
    }
})

$script:Window.add_Closing({
    if ($script:IsShuttingDown) { return }
    $script:IsShuttingDown = $true
    if ($null -eq $PreviewPercent) { Save-WindowSettings }
    try { $script:LineTimer.Stop() } catch {}
    try { $script:ControlTimer.Stop() } catch {}
    Stop-AppServer
    try { $script:NotifyIcon.Visible = $false; $script:NotifyIcon.Dispose() } catch {}
    try { Remove-Item -LiteralPath $script:RunningPath -Force -ErrorAction SilentlyContinue } catch {}
    try { $script:InstanceMutex.ReleaseMutex() } catch {}
    try { $script:InstanceMutex.Dispose() } catch {}
})

$runningState = [ordered]@{
    processId = $PID
    startedAt = [DateTime]::UtcNow.ToString('o')
    version = '0.2.0'
}
[IO.File]::WriteAllText($script:RunningPath, ($runningState | ConvertTo-Json -Compress), [Text.Encoding]::ASCII)

Remove-ControlSignal -Signal 'show' | Out-Null
Remove-ControlSignal -Signal 'refresh' | Out-Null

$script:LineTimer.Start()
$script:ControlTimer.Start()

if ($null -ne $PreviewPercent) {
    $remaining = Limit-Number -Value ([double]$PreviewPercent) -Minimum 0.0 -Maximum 100.0
    $previewPlan = Get-PlanPresentation -PlanType $PreviewPlanType
    if ($PreviewHidePlan) { $script:ShowPlan = $false }
    $previewSnapshot = [pscustomobject]@{
        RemainingPercent = $remaining
        DisplayPercent = [int][Math]::Round($remaining, 0, [MidpointRounding]::AwayFromZero)
        UsedPercent = 100.0 - $remaining
        ResetsAt = [DateTime]::Now.AddDays(3).AddHours(2)
        AccentHex = Get-QuotaColorHex -RemainingPercent $remaining
        WindowName = 'preview'
        WindowDurationMins = 10080.0
        PlanType = $previewPlan.PlanType
        PlanLabel = $previewPlan.Label
        PlanColorHex = $previewPlan.ColorHex
        UpdatedAt = [DateTime]::Now
    }
    Show-QuotaSnapshot -Snapshot $previewSnapshot
    if ($PreviewOffline) { Show-OfflineState -Message $script:Strings.offline }
} else {
    Start-AppServer
}

if (-not [string]::IsNullOrWhiteSpace($CapturePath)) {
    $script:Window.add_ContentRendered({
        $script:Window.Dispatcher.BeginInvoke([Action]{
            Save-WindowPng -Path $CapturePath
            if ($ExitAfterCapture) { Close-Widget }
        }, [Windows.Threading.DispatcherPriority]::ApplicationIdle) | Out-Null
    })
}

[void]$script:Window.ShowDialog()
