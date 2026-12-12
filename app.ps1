# WoW profession cooldown reminder.
# Launch with "Start WoW Cooldowns.vbs". config.json holds every character.

param(
    [switch]$Background,
    [switch]$UiTest
)

Set-StrictMode -Version 2
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "logic.ps1")

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if (-not ("Win32.IconNative" -as [type])) {
    Add-Type -Namespace Win32 -Name IconNative -MemberDefinition @"
[System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true)]
public static extern bool DestroyIcon(System.IntPtr handle);
"@
}

if (-not ("WowCd.SingleInstance" -as [type])) {
    Add-Type -Namespace WowCd -Name SingleInstance -MemberDefinition @"
public static System.Threading.Mutex Mutex;
public static bool Acquire() {
    bool created;
    Mutex = new System.Threading.Mutex(true, "Local\\WoWProfessionCooldowns", out created);
    return created;
}
"@
}

$script:ConfigPath = Join-Path $PSScriptRoot "config.json"
$script:StatePath = Join-Path $PSScriptRoot "state.json"
$script:BrushCache = @{}
$script:Config = $null
$script:State = $null
$script:Window = $null
$script:Tray = $null
$script:Ticker = $null
$script:Closing = $false
$script:ReallyQuit = $false
$script:ConfigBroken = $false
$script:ConfigError = ""
$script:SuspendSettings = $false
$script:StatusBlocks = @{}
$script:NextText = $null
$script:LastReadyKey = ""
$script:Notice = ""
$script:NoticeUntil = [datetimeoffset]::MinValue
$script:LastAlertLocal = ""
$script:IconIdle = $null
$script:IconAlert = $null
$script:DialogOutcome = $null
$script:StatusText = $null
$script:SoundCheck = $null
$script:StartupCheck = $null
$script:RemindBox = $null
$script:TopmostTimer = $null
$script:TimeLeftChosen = $false
$script:TimeLeftRemaining = [timespan]::Zero

function Brush([string]$Hex) {
    if (-not $script:BrushCache.ContainsKey($Hex)) {
        $color = [System.Windows.Media.ColorConverter]::ConvertFromString($Hex)
        $paint = New-Object System.Windows.Media.SolidColorBrush $color
        $paint.Freeze()
        $script:BrushCache[$Hex] = $paint
    }
    return $script:BrushCache[$Hex]
}

function Thick([double]$Left, [double]$Top, [double]$Right, [double]$Bottom) {
    return New-Object System.Windows.Thickness -ArgumentList $Left, $Top, $Right, $Bottom
}

function New-Text([string]$Text, [int]$Size, [string]$Color, [string]$Weight) {
    $block = New-Object System.Windows.Controls.TextBlock
    $block.Text = $Text
    $block.FontSize = $Size
    $block.Foreground = Brush $Color
    $block.TextWrapping = [System.Windows.TextWrapping]::Wrap
    if ($Weight -eq "SemiBold") { $block.FontWeight = [System.Windows.FontWeights]::SemiBold }
    return $block
}

function New-CdBitmap([bool]$Alert) {
    $bmp = New-Object System.Drawing.Bitmap 32, 32
    $graphics = [System.Drawing.Graphics]::FromImage($bmp)
    $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $graphics.Clear([System.Drawing.Color]::Transparent)
    $fill = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 36, 24, 12))
    $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(255, 228, 195, 106), 2)
    $graphics.FillEllipse($fill, 1, 1, 30, 30)
    $graphics.DrawEllipse($pen, 1, 1, 30, 30)
    $font = New-Object System.Drawing.Font -ArgumentList @("Segoe UI", [single]8.5, [System.Drawing.FontStyle]::Bold)
    $gold = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 228, 195, 106))
    $format = New-Object System.Drawing.StringFormat
    $format.Alignment = [System.Drawing.StringAlignment]::Center
    $format.LineAlignment = [System.Drawing.StringAlignment]::Center
    $rect = New-Object System.Drawing.RectangleF -ArgumentList 0, 0.5, 32, 32
    $graphics.DrawString("CD", $font, $gold, $rect, $format)
    if ($Alert) {
        $red = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 226, 68, 58))
        $graphics.FillEllipse($red, 18, 1, 12, 12)
        $red.Dispose()
    }
    $graphics.Dispose()
    $pen.Dispose()
    $fill.Dispose()
    $gold.Dispose()
    $font.Dispose()
    $format.Dispose()
    return $bmp
}

function Convert-BitmapToIcon($Bitmap) {
    $handle = $Bitmap.GetHicon()
    $icon = [System.Drawing.Icon]::FromHandle($handle)
    $owned = $icon.Clone()
    $icon.Dispose()
    [Win32.IconNative]::DestroyIcon($handle) | Out-Null
    return $owned
}

function Convert-BitmapSource($Bitmap) {
    $stream = New-Object System.IO.MemoryStream
    $Bitmap.Save($stream, [System.Drawing.Imaging.ImageFormat]::Png)
    $stream.Position = 0
    $image = New-Object System.Windows.Media.Imaging.BitmapImage
    $image.BeginInit()
    $image.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $image.StreamSource = $stream
    $image.EndInit()
    $image.Freeze()
    $stream.Dispose()
    return $image
}

function Set-Status([string]$Message) {
    $script:Notice = $Message
    $script:NoticeUntil = [datetimeoffset]::Now.AddSeconds(15)
    Update-StatusLine
}

function Update-Tray([int]$ReadyCount) {
    if ($null -eq $script:Tray) { return }
    try {
        if ($ReadyCount -gt 0) {
            $script:Tray.Icon = $script:IconAlert
            $script:Tray.Text = "WoW cooldowns: $ReadyCount ready"
        } else {
            $script:Tray.Icon = $script:IconIdle
            $script:Tray.Text = "WoW cooldowns: none ready"
        }
    } catch {}
}

function Update-StatusLine {
    if ($null -eq $script:StatusText) { return }
    $now = [datetimeoffset]::Now
    $ready = 0
    $tracked = 0
    foreach ($entry in (Get-EntryList $script:Config.Entries)) {
        $tracked++
        if (Test-CooldownReady (Get-CooldownTimer $script:State $entry.Id) $now) { $ready++ }
    }
    $line = "$ready ready   ·   $tracked tracked"
    if ($script:LastAlertLocal) { $line += "   ·   last alert $($script:LastAlertLocal)" }
    if ($script:Notice -and $now -lt $script:NoticeUntil) { $line += "   ·   $($script:Notice)" }
    $script:StatusText.Text = $line
    Update-Tray $ready
}

function Save-AppConfig {
    if ($script:ConfigBroken) {
        throw "config.json could not be read, so it was left unchanged. Fix the file, then click Reload."
    }
    Export-CooldownConfig $script:ConfigPath $script:Config
}

function Save-AppState {
    Export-CooldownState $script:StatePath $script:State
}

function Set-RunAtStartup([bool]$Enabled) {
    $name = "WoWProfessionCooldowns"
    $key = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
    if ($Enabled) {
        $vbs = Join-Path $PSScriptRoot "Start WoW Cooldowns.vbs"
        $wscript = Join-Path $env:SystemRoot "System32\wscript.exe"
        New-ItemProperty -Path $key -Name $name -Value "`"$wscript`" `"$vbs`" background" -PropertyType String -Force | Out-Null
    } else {
        Remove-ItemProperty -Path $key -Name $name -ErrorAction SilentlyContinue
    }
}

function Show-Toast([string]$Title, [string]$Message) {
    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
    [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
    $safeTitle = [System.Security.SecurityElement]::Escape($Title)
    $safeMessage = [System.Security.SecurityElement]::Escape($Message)
    $xmlText = @"
<toast>
  <visual>
    <binding template="ToastGeneric">
      <text>$safeTitle</text>
      <text>$safeMessage</text>
    </binding>
  </visual>
</toast>
"@
    $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
    $xml.LoadXml($xmlText)
    $toast = [Windows.UI.Notifications.ToastNotification]::new($xml)
    $appId = "{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe"
    $notifier = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId)
    $notifier.Show($toast)
}

function Send-CooldownAlert($ReadyEntries, [bool]$Fresh) {
    $entries = Get-EntryList $ReadyEntries
    $count = $entries.Count
    if ($count -eq 0) { return }
    if ($count -eq 1) { $title = "Profession cooldown ready" }
    else { $title = "$count profession cooldowns ready" }

    $lines = New-Object System.Collections.Generic.List[string]
    $shown = 0
    foreach ($entry in $entries) {
        if ($shown -ge 6) { break }
        $lines.Add("$(Get-CooldownWho $entry) - $($entry.Profession)")
        $shown++
    }
    if ($count -gt 6) { $lines.Add("+$($count - 6) more") }
    $body = [string]::Join("`n", $lines.ToArray())

    $toastOk = $true
    try { Show-Toast $title $body } catch { $toastOk = $false }
    if (-not $toastOk -and $null -ne $script:Tray) {
        try { $script:Tray.ShowBalloonTip(12000, $title, ($body -replace "`n", " | "), [System.Windows.Forms.ToolTipIcon]::Info) } catch {}
    }
    if ($Fresh -and $script:Config.PlaySound) {
        try { [System.Media.SystemSounds]::Exclamation.Play() } catch {}
    }
    $script:LastAlertLocal = [datetimeoffset]::Now.ToLocalTime().ToString("h:mm tt")
    if ($Fresh) { Show-MainWindow -Top }
    Update-StatusLine
}

function Show-MainWindow {
    param([switch]$Top)
    if ($null -eq $script:Window) { return }
    $script:Window.Show()
    if ($script:Window.WindowState -eq "Minimized") { $script:Window.WindowState = "Normal" }
    $script:Window.Activate() | Out-Null
    if ($Top) {
        $script:Window.Topmost = $true
        if ($script:TopmostTimer) { $script:TopmostTimer.Stop() }
        $script:TopmostTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:TopmostTimer.Interval = [timespan]::FromMilliseconds(900)
        $script:TopmostTimer.Add_Tick({
            $script:Window.Topmost = $false
            $script:TopmostTimer.Stop()
        })
        $script:TopmostTimer.Start()
    }
}

function Save-WindowPlacement {
    if ($null -eq $script:Window -or -not $script:Window.IsVisible) { return }
    if ($script:Window.WindowState.ToString() -ne "Normal") { return }
    $script:State.Window = [pscustomobject]@{
        Left   = [int]$script:Window.Left
        Top    = [int]$script:Window.Top
        Width  = [int]$script:Window.ActualWidth
        Height = [int]$script:Window.ActualHeight
    }
}

function Restore-WindowPlacement {
    $placed = $script:State.Window
    if ($null -eq $placed) { return }
    $left = 0.0
    $top = 0.0
    $width = 0.0
    $height = 0.0
    if (-not [double]::TryParse("$($placed.Left)", [ref]$left)) { return }
    if (-not [double]::TryParse("$($placed.Top)", [ref]$top)) { return }
    if (-not [double]::TryParse("$($placed.Width)", [ref]$width)) { return }
    if (-not [double]::TryParse("$($placed.Height)", [ref]$height)) { return }
    if ($width -lt 400 -or $height -lt 300) { return }
    $boundsLeft = [System.Windows.SystemParameters]::VirtualScreenLeft
    $boundsTop = [System.Windows.SystemParameters]::VirtualScreenTop
    $boundsWidth = [System.Windows.SystemParameters]::VirtualScreenWidth
    $boundsHeight = [System.Windows.SystemParameters]::VirtualScreenHeight
    if ($left -gt ($boundsLeft + $boundsWidth - 80)) { return }
    if ($top -gt ($boundsTop + $boundsHeight - 80)) { return }
    if (($left + $width) -lt ($boundsLeft + 80)) { return }
    $script:Window.WindowStartupLocation = "Manual"
    $script:Window.Left = $left
    $script:Window.Top = $top
    $script:Window.Width = $width
    $script:Window.Height = $height
}

function Load-AppData {
    $result = Import-CooldownConfig $script:ConfigPath
    if (-not $result.Ok) {
        $script:ConfigBroken = $true
        $script:ConfigError = "config.json could not be read: $($result.Error)"
        $script:Config = New-DefaultConfig
    } else {
        $script:ConfigBroken = $false
        $script:ConfigError = ""
        $script:Config = $result.Config
        if ($result.Missing) { Export-CooldownConfig $script:ConfigPath $script:Config }
    }
    $script:State = Import-CooldownState $script:StatePath
    Sync-TimerState $script:State $script:Config
}

function Apply-SettingsToUi {
    $script:SuspendSettings = $true
    $script:SoundCheck.IsChecked = [bool]$script:Config.PlaySound
    $script:StartupCheck.IsChecked = [bool]$script:Config.StartWithWindows
    $script:RemindBox.Text = [string]$script:Config.RemindAgainMinutes
    $script:SuspendSettings = $false
}

function Save-SettingsFromUi {
    if ($script:SuspendSettings) { return }
    $minutes = 0
    if (-not [int]::TryParse($script:RemindBox.Text.Trim(), [ref]$minutes)) {
        Set-Status "Remind again must be a whole number of minutes."
        return
    }
    if ($minutes -lt 0) { $minutes = 0 }
    if ($minutes -gt 10080) { $minutes = 10080 }
    $script:Config.RemindAgainMinutes = $minutes
    $script:Config.PlaySound = [bool]($script:SoundCheck.IsChecked -eq $true)
    $script:Config.StartWithWindows = [bool]($script:StartupCheck.IsChecked -eq $true)
    try {
        Save-AppConfig
        Set-RunAtStartup $script:Config.StartWithWindows
    } catch {
        Set-Status $_.Exception.Message
    }
}

function Update-VisibleTimes {
    $now = [datetimeoffset]::Now
    foreach ($entry in (Get-EntryList $script:Config.Entries)) {
        if (-not $script:StatusBlocks.ContainsKey($entry.Id)) { continue }
        $views = $script:StatusBlocks[$entry.Id]
        $timer = Get-CooldownTimer $script:State $entry.Id
        if (Test-CooldownReady $timer $now) {
            $views.Status.Text = "Ready"
            $views.Status.Foreground = Brush "#7DFFA8"
            $views.Detail.Text = "Waiting for you to craft it"
        } else {
            $views.Status.Text = Format-Remaining ($timer.ReadyAt - $now)
            $views.Status.Foreground = Brush "#E4C36A"
            $views.Detail.Text = "Ready $(Format-ReadyAt $timer.ReadyAt $now)"
        }
    }
    if ($null -ne $script:NextText) {
        $soonest = Get-SoonestCooldown $script:Config.Entries $script:State $now
        if ($null -eq $soonest) {
            $script:NextText.Text = "Nothing is counting down."
        } else {
            $left = Format-Remaining ($soonest.ReadyAt - $now)
            $script:NextText.Text = "Next up: $(Get-CooldownWho $soonest.Entry) in $left"
        }
    }
    Update-StatusLine
}

function Get-ReadyKey {
    $now = [datetimeoffset]::Now
    $ids = New-Object System.Collections.Generic.List[string]
    foreach ($entry in (Get-EntryList $script:Config.Entries)) {
        if (Test-CooldownReady (Get-CooldownTimer $script:State $entry.Id) $now) { $ids.Add($entry.Id) }
    }
    return ($ids -join "|")
}

function New-ActionButton([string]$Label, [string]$StyleName) {
    $button = New-Object System.Windows.Controls.Button
    $button.Content = $Label
    $button.Style = $script:Window.FindResource($StyleName)
    return $button
}

function Register-CharacterEdit($Button, [string]$Id) {
    $Button.Add_Click({
        try { Apply-DialogOutcome (Show-CharacterDialog (Find-CooldownEntry $script:Config $Id)) }
        catch { Set-Status $_.Exception.Message }
    }.GetNewClosure()) | Out-Null
}

function Register-Click($Button, [string]$Id, [string]$Action) {
    $Button.Add_Click({
        try {
            if ($Action -eq "done") { Complete-Cooldown $Id ([timespan]::Zero) }
            elseif ($Action -eq "remaining") { Show-TimeLeftFor $Id }
        } catch {
            Set-Status $_.Exception.Message
        }
    }.GetNewClosure()) | Out-Null
}

function New-CooldownCard($Entry, [bool]$Ready) {
    $card = New-Object System.Windows.Controls.Border
    $card.Background = Brush "#2C1E12"
    $card.CornerRadius = New-Object System.Windows.CornerRadius 8
    $card.BorderThickness = Thick 1 1 1 1
    $card.Margin = Thick 0 0 0 8
    if ($Ready) { $card.BorderBrush = Brush "#2F6B45" } else { $card.BorderBrush = Brush "#4A3820" }

    $grid = New-Object System.Windows.Controls.Grid
    $accentColumn = New-Object System.Windows.Controls.ColumnDefinition
    $accentColumn.Width = New-Object System.Windows.GridLength 5
    $bodyColumn = New-Object System.Windows.Controls.ColumnDefinition
    $bodyColumn.Width = New-Object System.Windows.GridLength -ArgumentList 1, ([System.Windows.GridUnitType]::Star)
    $grid.ColumnDefinitions.Add($accentColumn) | Out-Null
    $grid.ColumnDefinitions.Add($bodyColumn) | Out-Null

    $accent = New-Object System.Windows.Controls.Border
    if ($Ready) { $accent.Background = Brush "#7DFFA8" } else { $accent.Background = Brush "#6A542C" }
    [System.Windows.Controls.Grid]::SetColumn($accent, 0)
    $grid.Children.Add($accent) | Out-Null

    $body = New-Object System.Windows.Controls.Grid
    $body.Margin = Thick 14 12 14 12
    $infoColumn = New-Object System.Windows.Controls.ColumnDefinition
    $infoColumn.Width = New-Object System.Windows.GridLength -ArgumentList 1, ([System.Windows.GridUnitType]::Star)
    $sideColumn = New-Object System.Windows.Controls.ColumnDefinition
    $sideColumn.Width = [System.Windows.GridLength]::Auto
    $body.ColumnDefinitions.Add($infoColumn) | Out-Null
    $body.ColumnDefinitions.Add($sideColumn) | Out-Null

    $info = New-Object System.Windows.Controls.StackPanel
    $profession = New-Text $Entry.Profession 13 "#E4C36A" "SemiBold"
    $cooldown = New-Text $Entry.Cooldown 18 "#F3EAD7" "SemiBold"
    $cooldown.Margin = Thick 0 2 12 0
    $every = New-Text (Format-Every $Entry.Duration) 12 "#B5A48A" ""
    $every.Margin = Thick 0 2 0 0
    $detail = New-Text "" 12 "#B5A48A" ""
    $detail.Margin = Thick 0 6 12 0
    $info.Children.Add($profession) | Out-Null
    $info.Children.Add($cooldown) | Out-Null
    $info.Children.Add($every) | Out-Null
    $info.Children.Add($detail) | Out-Null
    [System.Windows.Controls.Grid]::SetColumn($info, 0)
    $body.Children.Add($info) | Out-Null

    $side = New-Object System.Windows.Controls.StackPanel
    $side.VerticalAlignment = "Center"
    $side.Margin = Thick 8 0 0 0
    if ($Ready) { $status = New-Text "Ready" 18 "#7DFFA8" "SemiBold" }
    else { $status = New-Text "" 18 "#E4C36A" "SemiBold" }
    $status.HorizontalAlignment = "Right"
    $buttons = New-Object System.Windows.Controls.StackPanel
    $buttons.Orientation = "Horizontal"
    $buttons.HorizontalAlignment = "Right"
    $buttons.Margin = Thick 0 8 0 0
    if ($Ready) {
        $done = New-ActionButton "Done" "PrimaryButton"
        $done.ToolTip = "I finished this craft. Start the timer from now."
    } else {
        $done = New-ActionButton "Restart" "GhostButton"
        $done.ToolTip = "Start this timer over from now."
    }
    $remaining = New-ActionButton "Time left" "GhostButton"
    $remaining.ToolTip = "Set how much time is still left on this cooldown."
    $remaining.Margin = Thick 0 0 0 0
    Register-Click $done ([string]$Entry.Id) "done"
    Register-Click $remaining ([string]$Entry.Id) "remaining"
    $buttons.Children.Add($done) | Out-Null
    $buttons.Children.Add($remaining) | Out-Null
    $side.Children.Add($status) | Out-Null
    $side.Children.Add($buttons) | Out-Null
    [System.Windows.Controls.Grid]::SetColumn($side, 1)
    $body.Children.Add($side) | Out-Null

    [System.Windows.Controls.Grid]::SetColumn($body, 1)
    $grid.Children.Add($body) | Out-Null
    $card.Child = $grid
    $script:StatusBlocks[$Entry.Id] = [pscustomobject]@{ Status = $status; Detail = $detail }
    return $card
}

function New-ReadyStrip($Entries) {
    $box = New-Object System.Windows.Controls.Border
    $box.Background = Brush "#1C3324"
    $box.BorderBrush = Brush "#2F6B45"
    $box.BorderThickness = Thick 1 1 1 1
    $box.CornerRadius = New-Object System.Windows.CornerRadius 8
    $box.Padding = Thick 12 10 12 10
    $box.Margin = Thick 0 4 0 16
    $stack = New-Object System.Windows.Controls.StackPanel
    $stack.Children.Add((New-Text "Ready now" 14 "#7DFFA8" "SemiBold")) | Out-Null
    $wrap = New-Object System.Windows.Controls.WrapPanel
    $wrap.Margin = Thick 0 8 0 0
    foreach ($entry in $Entries) {
        $chip = New-Object System.Windows.Controls.Border
        $chip.Background = Brush "#243528"
        $chip.CornerRadius = New-Object System.Windows.CornerRadius 6
        $chip.Padding = Thick 10 6 8 6
        $chip.Margin = Thick 0 0 8 8
        $row = New-Object System.Windows.Controls.StackPanel
        $row.Orientation = "Horizontal"
        $label = New-Text (Get-CooldownWho $entry) 13 "#F3EAD7" ""
        $label.VerticalAlignment = "Center"
        $label.Margin = Thick 0 0 8 0
        $button = New-ActionButton "Done" "PrimaryButton"
        $button.Margin = Thick 0 0 0 0
        Register-Click $button ([string]$entry.Id) "done"
        $row.Children.Add($label) | Out-Null
        $row.Children.Add($button) | Out-Null
        $chip.Child = $row
        $wrap.Children.Add($chip) | Out-Null
    }
    $stack.Children.Add($wrap) | Out-Null
    $box.Child = $stack
    return $box
}

function New-EmptyState {
    $stack = New-Object System.Windows.Controls.StackPanel
    $stack.Margin = Thick 8 12 8 0
    $title = New-Text "Add a character to start tracking." 20 "#F3EAD7" "SemiBold"
    $stack.Children.Add($title) | Out-Null
    $body = New-Text "Add each character and tick the cooldowns they have. Transmute Arcanite is 48 hours, Mooncloth is 95 hours, and Salt Shaker is 71 hours. The same craft on another character gets its own timer." 14 "#B5A48A" ""
    $body.Margin = Thick 0 8 0 0
    $stack.Children.Add($body) | Out-Null
    $hint = New-Text "Use Time left for a craft that is already partly done. Done starts the full timer after you craft it. The app stays in the tray and pings you when a timer is up." 14 "#B5A48A" ""
    $hint.Margin = Thick 0 8 0 0
    $stack.Children.Add($hint) | Out-Null
    $path = New-Text $script:ConfigPath 12 "#8C7B62" ""
    $path.Margin = Thick 0 10 0 0
    $stack.Children.Add($path) | Out-Null
    return $stack
}

function Update-List {
    $hostPanel = $script:Window.FindName("ListHost")
    $scroller = $script:Window.FindName("ListScroller")
    $offset = 0.0
    if ($null -ne $scroller) { $offset = $scroller.VerticalOffset }
    $hostPanel.Children.Clear()
    $script:StatusBlocks = @{}
    $script:NextText = $null

    if ($script:ConfigBroken) {
        $banner = New-Object System.Windows.Controls.Border
        $banner.Background = Brush "#4A2420"
        $banner.CornerRadius = New-Object System.Windows.CornerRadius 8
        $banner.Padding = Thick 12 10 12 10
        $banner.Margin = Thick 0 0 0 12
        $banner.Child = New-Text $script:ConfigError 13 "#FFD0C8" ""
        $hostPanel.Children.Add($banner) | Out-Null
    }
    foreach ($err in $script:Config.Errors) {
        if ([string]::IsNullOrWhiteSpace([string]$err)) { continue }
        $banner = New-Object System.Windows.Controls.Border
        $banner.Background = Brush "#4A2420"
        $banner.CornerRadius = New-Object System.Windows.CornerRadius 8
        $banner.Padding = Thick 12 10 12 10
        $banner.Margin = Thick 0 0 0 8
        $banner.Child = New-Text ([string]$err) 13 "#FFD0C8" ""
        $hostPanel.Children.Add($banner) | Out-Null
    }

    $entries = Get-EntryList $script:Config.Entries
    if ($entries.Count -eq 0) {
        $hostPanel.Children.Add((New-EmptyState)) | Out-Null
        Update-StatusLine
        return
    }

    $now = [datetimeoffset]::Now
    $ready = New-Object System.Collections.Generic.List[object]
    foreach ($entry in $entries) {
        if (Test-CooldownReady (Get-CooldownTimer $script:State $entry.Id) $now) { $ready.Add($entry) }
    }
    if ($ready.Count -gt 0) {
        $hostPanel.Children.Add((New-ReadyStrip $ready)) | Out-Null
    } else {
        $script:NextText = New-Text "" 14 "#B5A48A" ""
        $script:NextText.Margin = Thick 0 2 0 14
        $hostPanel.Children.Add($script:NextText) | Out-Null
    }

    $groups = Group-CooldownEntries $entries
    $showAccounts = $false
    foreach ($group in $groups) {
        if ($group.Account) { $showAccounts = $true }
    }
    $lastAccount = [char]0
    $haveAccount = $false
    foreach ($group in $groups) {
        if ($showAccounts) {
            $accountLabel = $group.Account
            if (-not $accountLabel) { $accountLabel = "No account" }
            if (-not $haveAccount -or $accountLabel -ne $lastAccount) {
                $header = New-Text $accountLabel.ToUpperInvariant() 12 "#E4C36A" "SemiBold"
                $header.Margin = Thick 0 10 0 4
                $hostPanel.Children.Add($header) | Out-Null
                $lastAccount = $accountLabel
                $haveAccount = $true
            }
        }
        if ($group.Character) {
            $characterRow = New-Object System.Windows.Controls.StackPanel
            $characterRow.Orientation = "Horizontal"
            $characterRow.Margin = Thick 0 8 0 6
            $characterRow.Children.Add((New-Text $group.Character 18 "#F3EAD7" "SemiBold")) | Out-Null
            if ($group.Realm) {
                $realm = New-Text "    $($group.Realm)" 14 "#B5A48A" ""
                $realm.VerticalAlignment = "Bottom"
                $characterRow.Children.Add($realm) | Out-Null
            }
            $editCharacter = New-ActionButton "Edit" "GhostButton"
            $editCharacter.Margin = Thick 12 0 0 0
            $editCharacter.VerticalAlignment = "Center"
            Register-CharacterEdit $editCharacter ([string]$group.Entries[0].Id)
            $characterRow.Children.Add($editCharacter) | Out-Null
            $hostPanel.Children.Add($characterRow) | Out-Null
        }
        foreach ($entry in $group.Entries) {
            $isReady = Test-CooldownReady (Get-CooldownTimer $script:State $entry.Id) $now
            $hostPanel.Children.Add((New-CooldownCard $entry $isReady)) | Out-Null
        }
    }

    Update-VisibleTimes
    if ($null -ne $scroller -and $offset -gt 0) {
        $script:ScrollRestoreViewer = $scroller
        $script:ScrollRestoreOffset = $offset
        $scroller.Dispatcher.BeginInvoke([action]{
            $script:ScrollRestoreViewer.ScrollToVerticalOffset($script:ScrollRestoreOffset)
        }, [System.Windows.Threading.DispatcherPriority]::Background) | Out-Null
    }
    $script:LastReadyKey = Get-ReadyKey
}

function Complete-Cooldown([string]$Id, [timespan]$Ago) {
    $entry = Find-CooldownEntry $script:Config $Id
    if ($null -eq $entry) { return }
    $now = [datetimeoffset]::Now
    $timer = Get-CooldownTimer $script:State $Id -Create
    $timer.ReadyAt = Get-CompletionReadyAt $now $entry.Duration $Ago
    if ($timer.ReadyAt -le $now) { $timer.LastNotifiedAt = $now }
    else { $timer.LastNotifiedAt = $null }
    Save-AppState
    Update-List
}

function Apply-DialogOutcome($Outcome) {
    if ($null -eq $Outcome) { return }
    if ($Outcome.Action -eq "delete") {
        Remove-CharacterEntries $script:Config $Outcome.OriginalKey
        Sync-TimerState $script:State $script:Config
        Save-AppConfig
        Save-AppState
        Update-List
        return
    }
    if ($Outcome.Action -ne "save") { return }
    $newIds = Set-CharacterCooldowns $script:Config $Outcome.Account $Outcome.Character $Outcome.Realm $Outcome.CooldownNames $Outcome.OriginalKey
    $now = [datetimeoffset]::Now
    foreach ($id in $newIds) {
        $timer = Get-CooldownTimer $script:State $id -Create
        $timer.LastNotifiedAt = $now
    }
    Sync-TimerState $script:State $script:Config
    Save-AppConfig
    Save-AppState
    Update-List
}

function Get-ButtonStyleXaml {
    return @'
<Style x:Key="PrimaryButton" TargetType="Button">
  <Setter Property="Background" Value="#E4C36A"/>
  <Setter Property="Foreground" Value="#1A1208"/>
  <Setter Property="FontWeight" Value="SemiBold"/>
  <Setter Property="FontSize" Value="13"/>
  <Setter Property="Padding" Value="12,7"/>
  <Setter Property="Margin" Value="0,0,8,0"/>
  <Setter Property="BorderThickness" Value="0"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="Button">
        <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True">
            <Setter TargetName="Bd" Property="Background" Value="#F3D78A"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False">
            <Setter TargetName="Bd" Property="Opacity" Value="0.45"/>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
<Style x:Key="GhostButton" TargetType="Button">
  <Setter Property="Background" Value="#3A2A18"/>
  <Setter Property="Foreground" Value="#F3EAD7"/>
  <Setter Property="FontSize" Value="13"/>
  <Setter Property="Padding" Value="12,7"/>
  <Setter Property="Margin" Value="0,0,8,0"/>
  <Setter Property="BorderThickness" Value="0"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="Button">
        <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True">
            <Setter TargetName="Bd" Property="Background" Value="#4E3A24"/>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
<Style x:Key="DangerButton" TargetType="Button">
  <Setter Property="Background" Value="#6A3030"/>
  <Setter Property="Foreground" Value="#F3EAD7"/>
  <Setter Property="FontSize" Value="13"/>
  <Setter Property="Padding" Value="12,7"/>
  <Setter Property="Margin" Value="0,0,8,0"/>
  <Setter Property="BorderThickness" Value="0"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="Button">
        <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True">
            <Setter TargetName="Bd" Property="Background" Value="#7A3A3A"/>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
<Style TargetType="TextBox">
  <Setter Property="Background" Value="#FFF8EC"/>
  <Setter Property="Foreground" Value="#1A1208"/>
  <Setter Property="BorderBrush" Value="#C9A66B"/>
  <Setter Property="Padding" Value="8,5"/>
  <Setter Property="FontSize" Value="14"/>
  <Setter Property="CaretBrush" Value="#1A1208"/>
  <Setter Property="VerticalContentAlignment" Value="Center"/>
</Style>
<Style TargetType="ComboBox">
  <Setter Property="Background" Value="#FFF8EC"/>
  <Setter Property="Foreground" Value="#1A1208"/>
  <Setter Property="BorderBrush" Value="#C9A66B"/>
  <Setter Property="Padding" Value="6,4"/>
  <Setter Property="FontSize" Value="14"/>
</Style>
<Style TargetType="CheckBox">
  <Setter Property="Foreground" Value="#F3EAD7"/>
  <Setter Property="VerticalAlignment" Value="Center"/>
  <Setter Property="Margin" Value="0,0,16,8"/>
</Style>
'@
}

function Show-CharacterDialog($Existing) {
    $dialog = New-Object System.Windows.Window
    $dialog.Title = "Add character"
    $dialog.Width = 460
    $dialog.SizeToContent = "Height"
    $dialog.ResizeMode = "NoResize"
    $dialog.WindowStartupLocation = "CenterOwner"
    $dialog.Owner = $script:Window
    $dialog.Background = Brush "#140E09"
    $dialog.Foreground = Brush "#F3EAD7"
    $dialog.FontFamily = "Segoe UI"
    $dialog.ShowInTaskbar = $false

    $stack = New-Object System.Windows.Controls.StackPanel
    $stack.Margin = Thick 22 18 22 18
    $accountLabel = New-Text "Account" 13 "#B5A48A" ""
    $stack.Children.Add($accountLabel) | Out-Null
    $accountBox = New-Object System.Windows.Controls.TextBox
    $accountBox.Margin = Thick 0 4 0 12
    $stack.Children.Add($accountBox) | Out-Null
    $stack.Children.Add((New-Text "Character" 13 "#B5A48A" "")) | Out-Null
    $characterBox = New-Object System.Windows.Controls.TextBox
    $characterBox.Margin = Thick 0 4 0 12
    $stack.Children.Add($characterBox) | Out-Null
    $stack.Children.Add((New-Text "Realm" 13 "#B5A48A" "")) | Out-Null
    $realmBox = New-Object System.Windows.Controls.TextBox
    $realmBox.Margin = Thick 0 4 0 12
    $stack.Children.Add($realmBox) | Out-Null
    $stack.Children.Add((New-Text "Cooldowns on this character" 13 "#B5A48A" "")) | Out-Null

    $owned = @{}
    $originalKey = ""
    if ($null -ne $Existing) {
        $dialog.Title = "Edit character"
        $originalKey = Get-IdentityKey $Existing
        $accountBox.Text = $Existing.Account
        $characterBox.Text = $Existing.Character
        $realmBox.Text = $Existing.Realm
        foreach ($entry in (Get-EntryList $script:Config.Entries)) {
            if ((Get-IdentityKey $entry) -eq $originalKey) {
                $owned[$entry.Cooldown.ToLowerInvariant()] = $true
            }
        }
    }

    $checks = @{}
    foreach ($type in (Get-FixedCooldownTypes)) {
        $box = New-Object System.Windows.Controls.CheckBox
        $box.Content = "$($type.Cooldown)   $($type.TimerText)"
        $box.Foreground = Brush "#F3EAD7"
        $box.FontSize = 14
        $box.Margin = Thick 0 8 0 0
        if ($owned.ContainsKey($type.Cooldown.ToLowerInvariant())) { $box.IsChecked = $true }
        $checks[$type.Cooldown] = $box
        $stack.Children.Add($box) | Out-Null
    }

    $error = New-Text "" 13 "#E07060" ""
    $error.Margin = Thick 0 12 0 0
    $stack.Children.Add($error) | Out-Null
    # Click handlers must use $script: only. GetNewClosure gives them a private script scope,
    # so a save looked successful and then vanished.
    $script:CharDlg = [pscustomobject]@{
        Dialog      = $dialog
        Account     = $accountBox
        Character   = $characterBox
        Realm       = $realmBox
        Checks      = $checks
        Error       = $error
        OriginalKey = $originalKey
    }
    $actions = New-Object System.Windows.Controls.StackPanel
    $actions.Orientation = "Horizontal"
    $actions.HorizontalAlignment = "Right"
    $actions.Margin = Thick 0 8 0 0
    if ($originalKey) {
        $delete = New-ActionButton "Remove character" "DangerButton"
        $delete.Add_Click({
            $answer = [System.Windows.MessageBox]::Show(
                "Remove this character and all of their cooldowns?",
                "Remove character",
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Question)
            if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
            $script:DialogOutcome = [pscustomobject]@{ Action = "delete"; OriginalKey = [string]$script:CharDlg.OriginalKey }
            $script:CharDlg.Dialog.DialogResult = $true
        }) | Out-Null
        $actions.Children.Add($delete) | Out-Null
    }
    $cancel = New-ActionButton "Cancel" "GhostButton"
    $cancel.IsCancel = $true
    $save = New-ActionButton "Save" "PrimaryButton"
    $save.Margin = Thick 0 0 0 0
    $save.IsDefault = $true
    $save.Add_Click({
        try {
            $script:DialogOutcome = Get-CharacterDialogOutcome $script:CharDlg
            $script:CharDlg.Dialog.DialogResult = $true
        } catch {
            $script:CharDlg.Error.Text = $_.Exception.Message
        }
    }) | Out-Null
    $actions.Children.Add($cancel) | Out-Null
    $actions.Children.Add($save) | Out-Null
    $stack.Children.Add($actions) | Out-Null
    $dialog.Content = $stack
    $script:DialogOutcome = $null
    [void]$dialog.ShowDialog()
    $outcome = $script:DialogOutcome
    $script:DialogOutcome = $null
    return $outcome
}

function Show-TimeLeftDialog($Entry) {
    $dialog = New-Object System.Windows.Window
    $dialog.Title = "Time left"
    $dialog.Width = 440
    $dialog.SizeToContent = "Height"
    $dialog.ResizeMode = "NoResize"
    $dialog.WindowStartupLocation = "CenterOwner"
    $dialog.Owner = $script:Window
    $dialog.Background = Brush "#140E09"
    $dialog.Foreground = Brush "#F3EAD7"
    $dialog.FontFamily = "Segoe UI"
    $dialog.ShowInTaskbar = $false

    $stack = New-Object System.Windows.Controls.StackPanel
    $stack.Margin = Thick 22 18 22 18
    $stack.Children.Add((New-Text "$(Get-CooldownWho $Entry) - $($Entry.Profession)" 16 "#F3EAD7" "SemiBold")) | Out-Null
    $help = New-Text "Enter how much time is still left. This cooldown is $(Format-TimerText $Entry.Duration) long." 13 "#B5A48A" ""
    $help.Margin = Thick 0 6 0 12
    $stack.Children.Add($help) | Out-Null

    $current = Get-CooldownTimer $script:State $Entry.Id
    $leftHours = 0
    $leftMinutes = 0
    $now = [datetimeoffset]::Now
    if ($null -ne $current.ReadyAt -and $current.ReadyAt -gt $now) {
        $left = $current.ReadyAt - $now
        $leftHours = [int][Math]::Floor($left.TotalHours)
        $leftMinutes = [int]$left.Minutes
    }

    $script:TimeLeftChosen = $false
    $script:TimeLeftRemaining = [timespan]::Zero
    $script:TimeDlg = [pscustomobject]@{
        Dialog   = $dialog
        Hours    = $null
        Minutes  = $null
        Error    = $null
        Max      = $Entry.Duration
        MaxLabel = (Format-TimerText $Entry.Duration)
    }
    $readyNow = New-ActionButton "Ready now" "GhostButton"
    $readyNow.Margin = Thick 0 0 0 12
    $readyNow.HorizontalAlignment = "Left"
    $readyNow.Add_Click({
        $script:TimeLeftChosen = $true
        $script:TimeLeftRemaining = [timespan]::Zero
        $script:TimeDlg.Dialog.DialogResult = $true
    }) | Out-Null
    $stack.Children.Add($readyNow) | Out-Null

    $custom = New-Object System.Windows.Controls.StackPanel
    $custom.Orientation = "Horizontal"
    $custom.Margin = Thick 0 0 0 8
    $hours = New-Object System.Windows.Controls.TextBox
    $hours.Width = 70
    $hours.Text = [string]$leftHours
    $mins = New-Object System.Windows.Controls.TextBox
    $mins.Width = 70
    $mins.Text = [string]$leftMinutes
    $hoursLabel = New-Text "hours" 13 "#F3EAD7" ""
    $hoursLabel.VerticalAlignment = "Center"
    $hoursLabel.Margin = Thick 8 0 12 0
    $minsLabel = New-Text "minutes left" 13 "#F3EAD7" ""
    $minsLabel.VerticalAlignment = "Center"
    $minsLabel.Margin = Thick 8 0 0 0
    $custom.Children.Add($hours) | Out-Null
    $custom.Children.Add($hoursLabel) | Out-Null
    $custom.Children.Add($mins) | Out-Null
    $custom.Children.Add($minsLabel) | Out-Null
    $stack.Children.Add($custom) | Out-Null

    $error = New-Text "" 13 "#E07060" ""
    $stack.Children.Add($error) | Out-Null
    $script:TimeDlg.Hours = $hours
    $script:TimeDlg.Minutes = $mins
    $script:TimeDlg.Error = $error
    $actions = New-Object System.Windows.Controls.StackPanel
    $actions.Orientation = "Horizontal"
    $actions.HorizontalAlignment = "Right"
    $apply = New-ActionButton "Set time left" "PrimaryButton"
    $apply.Add_Click({
        try {
            $dlg = $script:TimeDlg
            $h = 0
            $m = 0
            if (-not [int]::TryParse($dlg.Hours.Text.Trim(), [ref]$h) -or -not [int]::TryParse($dlg.Minutes.Text.Trim(), [ref]$m)) {
                $dlg.Error.Text = "Hours and minutes must be whole numbers."
                return
            }
            if ($h -lt 0 -or $m -lt 0) { $dlg.Error.Text = "Time left cannot be negative."; return }
            $span = [timespan]::FromHours($h).Add([timespan]::FromMinutes($m))
            if ($span -gt $dlg.Max) { $dlg.Error.Text = "Time left cannot be longer than $($dlg.MaxLabel)."; return }
            $script:TimeLeftChosen = $true
            $script:TimeLeftRemaining = $span
            $dlg.Dialog.DialogResult = $true
        } catch {
            $script:TimeDlg.Error.Text = $_.Exception.Message
        }
    }) | Out-Null
    $cancel = New-ActionButton "Cancel" "GhostButton"
    $cancel.Margin = Thick 0 0 0 0
    $cancel.IsCancel = $true
    $actions.Children.Add($apply) | Out-Null
    $actions.Children.Add($cancel) | Out-Null
    $stack.Children.Add($actions) | Out-Null
    $dialog.Content = $stack
    [void]$dialog.ShowDialog()
    if (-not $script:TimeLeftChosen) { return $null }
    return $script:TimeLeftRemaining
}

function Set-TimeLeft([string]$Id, [timespan]$Remaining) {
    $entry = Find-CooldownEntry $script:Config $Id
    if ($null -eq $entry) { return }
    $now = [datetimeoffset]::Now
    $timer = Get-CooldownTimer $script:State $Id -Create
    $timer.ReadyAt = Get-ReadyAtFromRemaining $now $Remaining $entry.Duration
    if ($timer.ReadyAt -le $now) { $timer.LastNotifiedAt = $now }
    else { $timer.LastNotifiedAt = $null }
    Save-AppState
    Update-List
}

function Show-TimeLeftFor([string]$Id) {
    $entry = Find-CooldownEntry $script:Config $Id
    if ($null -eq $entry) { return }
    $remaining = Show-TimeLeftDialog $entry
    if ($null -eq $remaining) { return }
    Set-TimeLeft $Id $remaining
}

function Open-ConfigFile {
    if (-not (Test-Path -LiteralPath $script:ConfigPath)) {
        try { Save-AppConfig } catch { Set-Status $_.Exception.Message; return }
    }
    try { Invoke-Item -LiteralPath $script:ConfigPath }
    catch { Start-Process notepad.exe -ArgumentList $script:ConfigPath }
}

function Reload-ConfigFile {
    $result = Import-CooldownConfig $script:ConfigPath
    if (-not $result.Ok) {
        $script:ConfigBroken = $true
        $script:ConfigError = "config.json could not be read: $($result.Error)"
        Set-Status $script:ConfigError
        Update-List
        return
    }
    $script:ConfigBroken = $false
    $script:ConfigError = ""
    $script:Config = $result.Config
    Sync-TimerState $script:State $script:Config
    Save-AppState
    Apply-SettingsToUi
    if (-not $script:ConfigBroken) { Set-RunAtStartup ([bool]$script:Config.StartWithWindows) }
    Update-List
    Set-Status "Reloaded config.json."
}

function Invoke-TestAlert {
    try {
        Show-Toast "WoW Profession Cooldowns" "Alerts are working. A cooldown looks like this when it is ready."
        if ($script:Config.PlaySound) { [System.Media.SystemSounds]::Exclamation.Play() }
        $script:LastAlertLocal = [datetimeoffset]::Now.ToLocalTime().ToString("h:mm tt")
        Set-Status "Sent a test alert."
    } catch {
        Set-Status "Alert failed: $($_.Exception.Message)"
    }
}

function Invoke-ReminderTick {
    if ($script:Closing) { return }
    try {
        $key = Get-ReadyKey
        if ($key -ne $script:LastReadyKey) { Update-List }
        else { Update-VisibleTimes }

        $now = [datetimeoffset]::Now
        $due = New-Object System.Collections.Generic.List[object]
        $fresh = $false
        foreach ($entry in (Get-EntryList $script:Config.Entries)) {
            $timer = Get-CooldownTimer $script:State $entry.Id
            if (Test-NotificationDue $timer $now ([int]$script:Config.RemindAgainMinutes)) {
                if ($null -eq $timer.LastNotifiedAt) { $fresh = $true }
                $due.Add($entry)
            }
        }
        if ($due.Count -gt 0) {
            foreach ($entry in $due) {
                $timer = Get-CooldownTimer $script:State $entry.Id -Create
                $timer.LastNotifiedAt = $now
            }
            Save-AppState
            $ready = New-Object System.Collections.Generic.List[object]
            foreach ($entry in (Get-EntryList $script:Config.Entries)) {
                if (Test-CooldownReady (Get-CooldownTimer $script:State $entry.Id) $now) { $ready.Add($entry) }
            }
            Send-CooldownAlert $ready $fresh
        }
    } catch {
        Set-Status $_.Exception.Message
    }
}

function Stop-Tray {
    if ($null -eq $script:Tray) { return }
    try {
        $script:Tray.Visible = $false
        $script:Tray.Dispose()
    } catch {}
    $script:Tray = $null
}

function Close-App {
    $script:ReallyQuit = $true
    $script:Closing = $true
    if ($script:Ticker) { $script:Ticker.Stop() }
    Save-WindowPlacement
    try { Save-AppState } catch {}
    Stop-Tray
    if ($null -ne $script:Window) { $script:Window.Close() }
    if ($null -ne [System.Windows.Application]::Current) {
        [System.Windows.Application]::Current.Shutdown()
    }
}

function Start-TrayIcon {
    try {
        $idleBitmap = New-CdBitmap $false
        $alertBitmap = New-CdBitmap $true
        $script:IconIdle = Convert-BitmapToIcon $idleBitmap
        $script:IconAlert = Convert-BitmapToIcon $alertBitmap
        $script:Window.Icon = Convert-BitmapSource $idleBitmap
        $idleBitmap.Dispose()
        $alertBitmap.Dispose()

        $tray = New-Object System.Windows.Forms.NotifyIcon
        $tray.Icon = $script:IconIdle
        $tray.Text = "WoW cooldowns"
        $tray.Visible = $true
        $menu = New-Object System.Windows.Forms.ContextMenuStrip
        $showItem = $menu.Items.Add("Show")
        $quitItem = $menu.Items.Add("Quit")
        $showItem.Add_Click({ Show-MainWindow }) | Out-Null
        $quitItem.Add_Click({ Close-App }) | Out-Null
        $tray.ContextMenuStrip = $menu
        $tray.Add_DoubleClick({ Show-MainWindow }) | Out-Null
        $script:Tray = $tray
        return $true
    } catch {
        Set-Status "Tray icon failed: $($_.Exception.Message)"
        return $false
    }
}

function Start-WowCooldowns {
    if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne [System.Threading.ApartmentState]::STA) {
        [System.Windows.Forms.MessageBox]::Show("Start the app with Start WoW Cooldowns.vbs.")
        return
    }
    if (-not $UiTest) {
        if (-not [WowCd.SingleInstance]::Acquire()) {
            [System.Windows.Forms.MessageBox]::Show("WoW Profession Cooldowns is already running. Look for the CD icon in the system tray.", "WoW Profession Cooldowns")
            return
        }
    }

    Load-AppData
    if ($null -eq [System.Windows.Application]::Current) {
        $app = New-Object System.Windows.Application
    } else {
        $app = [System.Windows.Application]::Current
    }
    $app.ShutdownMode = [System.Windows.ShutdownMode]::OnExplicitShutdown
    $app.Add_Exit({ Stop-Tray })
    $styles = Get-ButtonStyleXaml
    $xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WoW Profession Cooldowns"
        Width="980" Height="740" MinWidth="860" MinHeight="520"
        WindowStartupLocation="CenterScreen"
        Background="#140E09" Foreground="#F3EAD7"
        FontFamily="Segoe UI" UseLayoutRounding="True">
  <Window.Resources>
$styles
  </Window.Resources>
  <DockPanel>
    <Border DockPanel.Dock="Top" Height="3" Background="#E4C36A"/>
    <Border DockPanel.Dock="Top" Background="#24180F" BorderBrush="#4A3820" BorderThickness="0,0,0,1" Padding="20,16,20,14">
      <Grid>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <StackPanel Margin="0,0,16,0">
          <TextBlock Text="Profession Cooldowns" FontSize="26" FontWeight="SemiBold" Foreground="#E4C36A"/>
          <TextBlock Text="Timers you enter yourself, so they work across accounts. This app does not read the game." Margin="0,4,0,0" Foreground="#B5A48A" TextWrapping="Wrap"/>
        </StackPanel>
        <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="AddButton" Content="Add character" Style="{StaticResource PrimaryButton}"/>
          <Button x:Name="ReloadButton" Content="Reload" Style="{StaticResource GhostButton}"/>
          <Button x:Name="EditFileButton" Content="Edit config" Style="{StaticResource GhostButton}"/>
          <Button x:Name="TestAlertButton" Content="Test alert" Style="{StaticResource GhostButton}"/>
        </StackPanel>
      </Grid>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="#24180F" BorderBrush="#4A3820" BorderThickness="0,1,0,0" Padding="20,12">
      <StackPanel>
        <WrapPanel VerticalAlignment="Center">
          <CheckBox x:Name="SoundCheck" Content="Play a sound"/>
          <TextBlock Text="Remind again every" VerticalAlignment="Center" Margin="0,0,8,8"/>
          <TextBox x:Name="RemindBox" Width="56" Margin="0,0,8,8" Text="60"/>
          <TextBlock Text="min while it is still ready. 0 alerts only once." VerticalAlignment="Center" Margin="0,0,16,8" Foreground="#B5A48A"/>
          <CheckBox x:Name="StartupCheck" Content="Start with Windows"/>
        </WrapPanel>
        <TextBlock x:Name="StatusText" Foreground="#B5A48A" TextWrapping="Wrap"/>
      </StackPanel>
    </Border>
    <ScrollViewer x:Name="ListScroller" VerticalScrollBarVisibility="Auto" Background="#140E09" Padding="20,14,20,16">
      <StackPanel x:Name="ListHost"/>
    </ScrollViewer>
  </DockPanel>
</Window>
"@

    $script:Window = [System.Windows.Markup.XamlReader]::Parse($xaml)
    $script:StatusText = $script:Window.FindName("StatusText")
    $script:SoundCheck = $script:Window.FindName("SoundCheck")
    $script:StartupCheck = $script:Window.FindName("StartupCheck")
    $script:RemindBox = $script:Window.FindName("RemindBox")
    Restore-WindowPlacement
    Apply-SettingsToUi
    if (-not $script:ConfigBroken) { Set-RunAtStartup ([bool]$script:Config.StartWithWindows) }

    $script:Window.FindName("AddButton").Add_Click({ try { Apply-DialogOutcome (Show-CharacterDialog $null) } catch { Set-Status $_.Exception.Message } }) | Out-Null
    $script:Window.FindName("ReloadButton").Add_Click({ Reload-ConfigFile }) | Out-Null
    $script:Window.FindName("EditFileButton").Add_Click({ Open-ConfigFile }) | Out-Null
    $script:Window.FindName("TestAlertButton").Add_Click({ Invoke-TestAlert }) | Out-Null
    $script:SoundCheck.Add_Click({ Save-SettingsFromUi }) | Out-Null
    $script:StartupCheck.Add_Click({ Save-SettingsFromUi }) | Out-Null
    $script:RemindBox.Add_LostFocus({ Save-SettingsFromUi }) | Out-Null

    $script:Window.Add_Closing({
        param($sender, $eventArgs)
        if ($script:ReallyQuit) { return }
        if ($null -eq $script:Tray) {
            $script:ReallyQuit = $true
            $script:Closing = $true
            if ($script:Ticker) { $script:Ticker.Stop() }
            return
        }
        $eventArgs.Cancel = $true
        Save-WindowPlacement
        try { Save-AppState } catch {}
        if (-not $script:State.SeenTrayHint) {
            [System.Windows.MessageBox]::Show(
                "WoW Profession Cooldowns keeps running in the system tray so it can remind you.`n`nRight-click the CD icon and choose Quit when you want it to exit.",
                "Still running")
            $script:State.SeenTrayHint = $true
            try { Save-AppState } catch {}
        }
        $script:Window.Hide()
    })

    $trayOk = Start-TrayIcon
    Update-List

    $script:Ticker = New-Object System.Windows.Threading.DispatcherTimer
    $script:Ticker.Interval = [timespan]::FromSeconds(1)
    $script:Ticker.Add_Tick({ Invoke-ReminderTick })
    $script:Ticker.Start()

    if ($UiTest) {
        $script:Window.Show()
        $script:UiCloser = New-Object System.Windows.Threading.DispatcherTimer
        $script:UiCloser.Interval = [timespan]::FromSeconds(1)
        $script:UiCloser.Add_Tick({
            $script:UiCloser.Stop()
            Close-App
        })
        $script:UiCloser.Start()
    } elseif ($Background -and $trayOk) {
        # Stay in the tray until a cooldown is ready.
    } else {
        $script:Window.Show()
    }

    $app.Run()
}

try {
    Start-WowCooldowns
} catch {
    $log = Join-Path $PSScriptRoot "error.log"
    $text = ($_ | Out-String)
    try { [System.IO.File]::WriteAllText($log, $text) } catch {}
    if (-not $UiTest) {
        try { [System.Windows.Forms.MessageBox]::Show($text, "WoW Profession Cooldowns") } catch {}
    }
    exit 1
}
