# Timer rules for the profession cooldown reminder.
# No UI in this file so it can be tested on its own.

Set-StrictMode -Version 2

function New-DefaultConfig {
    [pscustomobject]@{
        RemindAgainMinutes = 60
        PlaySound          = $true
        StartWithWindows   = $false
        Entries            = @()
        Errors             = @()
    }
}

function New-DefaultState {
    [pscustomobject]@{
        Timers       = @{}
        SeenTrayHint = $false
        Window       = $null
    }
}

function ConvertTo-BoolValue($Value, [bool]$Default) {
    if ($null -eq $Value) { return $Default }
    if ($Value -is [bool]) { return $Value }
    $text = "$Value".Trim().ToLowerInvariant()
    if ($text -in @("true", "yes", "1")) { return $true }
    if ($text -in @("false", "no", "0")) { return $false }
    return $Default
}

function Get-ObjectProperty($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

function Get-FirstText($Object, [string[]]$Names) {
    foreach ($name in $Names) {
        $value = Get-ObjectProperty $Object $name
        if ($null -eq $value) { continue }
        $text = "$value".Trim()
        if ($text.Length -gt 0) { return $text }
    }
    return ""
}

function Remove-JsonComments([string]$Text) {
    $sb = New-Object System.Text.StringBuilder
    $inString = $false
    $escaped = $false
    $chars = $Text.ToCharArray()
    $i = 0
    while ($i -lt $chars.Length) {
        $ch = $chars[$i]
        if ($inString) {
            [void]$sb.Append($ch)
            if ($escaped) {
                $escaped = $false
            } elseif ($ch -eq [char]92) {
                $escaped = $true
            } elseif ($ch -eq [char]'"') {
                $inString = $false
            }
            $i++
            continue
        }
        if ($ch -eq [char]'"') {
            $inString = $true
            [void]$sb.Append($ch)
            $i++
            continue
        }
        $hasNext = ($i + 1) -lt $chars.Length
        if ($hasNext -and $ch -eq [char]'/' -and $chars[$i + 1] -eq [char]'/') {
            $i += 2
            while ($i -lt $chars.Length -and $chars[$i] -ne [char]"`n") { $i++ }
            continue
        }
        if ($hasNext -and $ch -eq [char]'/' -and $chars[$i + 1] -eq [char]'*') {
            $i += 2
            while (($i + 1) -lt $chars.Length -and -not ($chars[$i] -eq [char]'*' -and $chars[$i + 1] -eq [char]'/')) {
                $i++
            }
            $i = [Math]::Min($i + 2, $chars.Length)
            continue
        }
        [void]$sb.Append($ch)
        $i++
    }
    return $sb.ToString()
}

function ConvertFrom-RelaxedJson([string]$Text) {
    if ($Text.Length -gt 0 -and [int]$Text[0] -eq 0xFEFF) {
        $Text = $Text.Substring(1)
    }
    $clean = Remove-JsonComments $Text
    $clean = [regex]::Replace($clean, ',(\s*[}\]])', '$1')
    return ($clean | ConvertFrom-Json)
}

function Parse-Duration($Value) {
    if ($null -eq $Value) { throw "Enter a timer such as 20h, 24h, 3d, or 7d." }
    if ($Value -is [timespan]) {
        if ($Value.TotalSeconds -le 0) { throw "Timer must be longer than 0." }
        return $Value
    }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]) {
        if ([double]$Value -le 0) { throw "Timer must be longer than 0." }
        return [timespan]::FromHours([double]$Value)
    }
    $text = "$Value".Trim().ToLowerInvariant() -replace '\s', ''
    if ($text.Length -eq 0) { throw "Enter a timer such as 20h, 24h, 3d, or 7d." }
    if ($text -match '^\d+(\.\d+)?$') {
        $hours = [double]$text
        if ($hours -le 0) { throw "Timer must be longer than 0." }
        return [timespan]::FromHours($hours)
    }

    $pattern = [regex]'(\d+(?:\.\d+)?)(w|d|h|m)'
    $found = $pattern.Matches($text)
    if ($found.Count -eq 0) { throw "Use a timer like 20h, 24h, 3d, 7d, 1d12h, or 90m." }
    $rebuilt = ""
    $minutes = 0.0
    foreach ($item in $found) {
        $rebuilt += $item.Value
        $amount = [double]$item.Groups[1].Value
        switch ($item.Groups[2].Value) {
            "w" { $minutes += $amount * 7 * 24 * 60 }
            "d" { $minutes += $amount * 24 * 60 }
            "h" { $minutes += $amount * 60 }
            "m" { $minutes += $amount }
        }
    }
    if ($rebuilt -ne $text) { throw "Use a timer like 20h, 24h, 3d, 7d, 1d12h, or 90m." }
    if ($minutes -le 0) { throw "Timer must be longer than 0." }
    return [timespan]::FromMinutes($minutes)
}

function Format-TimerText([timespan]$Duration) {
    $seconds = [int][Math]::Round($Duration.TotalSeconds)
    if ($seconds -lt 60) { return "1m" }
    # Keep timers under a week in hours, so 48h, 71h, and 95h stay written that way.
    if ($seconds -lt (168 * 3600)) {
        $hours = [int][Math]::Floor($seconds / 3600)
        $minutes = [int][Math]::Floor(($seconds % 3600) / 60)
        if ($hours -gt 0 -and $minutes -gt 0) { return "${hours}h${minutes}m" }
        if ($hours -gt 0) { return "${hours}h" }
        return "${minutes}m"
    }
    $days = [int][Math]::Floor($seconds / 86400)
    $hours = [int][Math]::Floor(($seconds % 86400) / 3600)
    $minutes = [int][Math]::Floor(($seconds % 3600) / 60)
    $text = "${days}d"
    if ($hours -gt 0) { $text += "${hours}h" }
    if ($minutes -gt 0) { $text += "${minutes}m" }
    return $text
}

function Get-CooldownWho($Entry) {
    $who = ""
    if ($Entry.Character) { $who = $Entry.Character.Trim() }
    if ($Entry.Account) {
        if ($who) { $who = "$who ($($Entry.Account))" }
        else { $who = $Entry.Account }
    }
    if ($who) { return "$who - $($Entry.Cooldown)" }
    return [string]$Entry.Cooldown
}

function Format-Every([timespan]$Duration) {
    return "every $(Format-TimerText $Duration)"
}

function Format-Remaining([timespan]$Remaining) {
    if ($Remaining.TotalSeconds -le 0) { return "Ready" }
    $total = [int][Math]::Floor($Remaining.TotalSeconds)
    $days = [int][Math]::Floor($total / 86400)
    $total = $total % 86400
    $hours = [int][Math]::Floor($total / 3600)
    $total = $total % 3600
    $minutes = [int][Math]::Floor($total / 60)
    $secs = $total % 60
    if ($days -gt 0) { return ("{0}d {1}h {2:00}m" -f $days, $hours, $minutes) }
    if ($hours -gt 0) { return ("{0}h {1:00}m" -f $hours, $minutes) }
    if ($minutes -gt 0) { return ("{0}m {1:00}s" -f $minutes, $secs) }
    return ("{0}s" -f $secs)
}

function Format-ReadyAt([datetimeoffset]$When, [datetimeoffset]$Now) {
    $local = $When.ToLocalTime()
    $nowLocal = $Now.ToLocalTime()
    $clock = $local.ToString("h:mm tt")
    if ($local.Date -eq $nowLocal.Date) { return "Today, $clock" }
    if ($local.Date -eq $nowLocal.Date.AddDays(1)) { return "Tomorrow, $clock" }
    return ($local.ToString("ddd, MMM d, ") + $clock)
}

function Get-Slug([string]$Text) {
    $slug = $Text.ToLowerInvariant()
    $slug = [regex]::Replace($slug, '[^a-z0-9]+', '-').Trim('-')
    if ([string]::IsNullOrWhiteSpace($slug)) { return "cooldown" }
    if ($slug.Length -gt 80) { return $slug.Substring(0, 80).Trim('-') }
    return $slug
}

function New-CooldownEntry {
    param(
        [string]$Id,
        [string]$Account,
        [string]$Character,
        [string]$Realm,
        [string]$Profession,
        [string]$Cooldown,
        [string]$TimerText,
        [timespan]$Duration
    )
    [pscustomobject]@{
        Id         = $Id
        Account    = $Account
        Character  = $Character
        Realm      = $Realm
        Profession = $Profession
        Cooldown   = $Cooldown
        TimerText  = $TimerText
        Duration   = $Duration
    }
}

function Get-IdentityKey($Entry) {
    $account = ""
    $character = ""
    $realm = ""
    if ($null -ne $Entry.Account) { $account = $Entry.Account.Trim().ToLowerInvariant() }
    if ($null -ne $Entry.Character) { $character = $Entry.Character.Trim().ToLowerInvariant() }
    if ($null -ne $Entry.Realm) { $realm = $Entry.Realm.Trim().ToLowerInvariant() }
    return "$account`n$character`n$realm"
}

function ConvertTo-ItemList($Value) {
    # ConvertFrom-Json turns a one-item JSON array into a single object.
    $list = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Value -or $Value -is [string]) { return ,$list }
    if ($Value -is [System.Array]) {
        foreach ($item in $Value) {
            if ($null -ne $item) { $list.Add($item) }
        }
        return ,$list
    }
    $list.Add($Value)
    return ,$list
}

function Get-EntryList($Entries) {
    $list = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Entries -or $Entries -is [string]) { return ,$list }
    if ($Entries -is [System.Collections.IList]) {
        foreach ($entry in $Entries) {
            if ($null -ne $entry) { $list.Add($entry) }
        }
        return ,$list
    }
    $list.Add($Entries)
    return ,$list
}

function New-CooldownId($Entries, [string]$Account, [string]$Character, [string]$Profession, [string]$Cooldown) {
    $base = Get-Slug "$Account|$Character|$Profession|$Cooldown"
    $used = @{}
    foreach ($entry in (Get-EntryList $Entries)) {
        $used[$entry.Id] = $true
    }
    if (-not $used.ContainsKey($base)) { return $base }
    $n = 2
    while ($used.ContainsKey("$base-$n")) { $n++ }
    return "$base-$n"
}

function Group-CooldownEntries($Entries) {
    $groups = New-Object System.Collections.Generic.List[object]
    $index = @{}
    foreach ($entry in (Get-EntryList $Entries)) {
        $key = Get-IdentityKey $entry
        if (-not $index.ContainsKey($key)) {
            $group = [pscustomobject]@{
                Account   = $entry.Account
                Character = $entry.Character
                Realm     = $entry.Realm
                Entries   = (New-Object System.Collections.Generic.List[object])
            }
            $index[$key] = $group
            $groups.Add($group)
        }
        $index[$key].Entries.Add($entry)
    }
    return ,$groups
}

function Import-CooldownConfig([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) {
        return [pscustomobject]@{
            Ok      = $true
            Missing = $true
            Config  = (New-DefaultConfig)
            Error   = $null
        }
    }

    try {
        $raw = [System.IO.File]::ReadAllText($Path)
        $data = ConvertFrom-RelaxedJson $raw
    } catch {
        return [pscustomobject]@{
            Ok      = $false
            Missing = $false
            Config  = $null
            Error   = $_.Exception.Message
        }
    }

    $config = New-DefaultConfig
    $remind = Get-ObjectProperty $data "remind_again_minutes"
    if ($null -eq $remind) { $remind = Get-ObjectProperty $data "remindAgainMinutes" }
    if ($null -ne $remind) {
        $parsed = 0
        if ([int]::TryParse("$remind", [ref]$parsed)) {
            if ($parsed -lt 0) { $parsed = 0 }
            if ($parsed -gt 10080) { $parsed = 10080 }
            $config.RemindAgainMinutes = $parsed
        } else {
            $config.Errors = @("remind_again_minutes must be a whole number of minutes.")
        }
    }

    $sound = Get-ObjectProperty $data "play_sound"
    if ($null -eq $sound) { $sound = Get-ObjectProperty $data "playSound" }
    $config.PlaySound = ConvertTo-BoolValue $sound $true

    $startup = Get-ObjectProperty $data "start_with_windows"
    if ($null -eq $startup) { $startup = Get-ObjectProperty $data "startWithWindows" }
    $config.StartWithWindows = ConvertTo-BoolValue $startup $false

    $rows = Get-ObjectProperty $data "cooldowns"
    if ($null -eq $rows) { $rows = Get-ObjectProperty $data "characters" }
    $flat = New-Object System.Collections.Generic.List[object]
    $errors = New-Object System.Collections.Generic.List[string]
    foreach ($existing in @($config.Errors)) {
        if ($existing) { $errors.Add([string]$existing) }
    }

    foreach ($row in (ConvertTo-ItemList $rows)) {
            $nested = Get-ObjectProperty $row "cooldowns"
            $nestedCharacter = Get-FirstText $row @("character", "name")
            if ($null -ne $nested -and $nestedCharacter) {
                $account = Get-FirstText $row @("account")
                $realm = Get-FirstText $row @("realm")
                $childIndex = 0
                foreach ($child in (ConvertTo-ItemList $nested)) {
                    $childIndex++
                    if ($null -eq $child) { continue }
                    $copy = [pscustomobject]@{
                        account    = $(if (Get-FirstText $child @("account")) { Get-FirstText $child @("account") } else { $account })
                        character  = $(if (Get-FirstText $child @("character")) { Get-FirstText $child @("character") } else { $nestedCharacter })
                        realm      = $(if (Get-FirstText $child @("realm")) { Get-FirstText $child @("realm") } else { $realm })
                        profession = Get-FirstText $child @("profession")
                        cooldown   = Get-FirstText $child @("cooldown", "name")
                        timer      = Get-ObjectProperty $child "timer"
                        duration   = Get-ObjectProperty $child "duration"
                        hours      = Get-ObjectProperty $child "hours"
                        id         = Get-FirstText $child @("id")
                    }
                    if ($null -eq $copy.timer -and $null -ne $copy.duration) { $copy.timer = $copy.duration }
                    if ($null -eq $copy.timer -and $null -ne $copy.hours) { $copy.timer = $copy.hours }
                    $flat.Add($copy)
                }
                continue
            }
            $flat.Add($row)
    }

    $entries = New-Object System.Collections.Generic.List[object]
    $usedIds = @{}
    $rowNumber = 0
    foreach ($row in $flat) {
        $rowNumber++
        try {
            $character = Get-FirstText $row @("character")
            $cooldown = Get-FirstText $row @("cooldown")
            if (-not $character) { $character = Get-FirstText $row @("name") }
            if (-not $cooldown -and (Get-FirstText $row @("character"))) {
                $cooldown = Get-FirstText $row @("name")
            }
            $profession = Get-FirstText $row @("profession")
            $account = Get-FirstText $row @("account")
            $realm = Get-FirstText $row @("realm")
            $timerValue = Get-ObjectProperty $row "timer"
            if ($null -eq $timerValue) { $timerValue = Get-ObjectProperty $row "duration" }
            if ($null -eq $timerValue) { $timerValue = Get-ObjectProperty $row "hours" }
            if (-not $profession -or -not $cooldown -or $null -eq $timerValue -or "$timerValue".Trim() -eq "") {
                throw "Profession, cooldown, and timer are required."
            }
            $duration = Parse-Duration $timerValue
            $timerText = Format-TimerText $duration
            $id = Get-FirstText $row @("id")
            if (-not $id) { $id = Get-Slug "$account|$character|$profession|$cooldown" }
            $base = $id
            $suffix = 2
            while ($usedIds.ContainsKey($id)) {
                $id = "$base-$suffix"
                $suffix++
            }
            $usedIds[$id] = $true
            $entries.Add((New-CooldownEntry $id $account $character $realm $profession $cooldown $timerText $duration))
        } catch {
            $errors.Add("Cooldown ${rowNumber}: $($_.Exception.Message)")
        }
    }

    if ($entries.Count -eq 0) {
        $config.Entries = @()
    } else {
        $config.Entries = $entries.ToArray()
    }
    if ($errors.Count -eq 0) {
        $config.Errors = @()
    } else {
        $config.Errors = $errors.ToArray()
    }

    return [pscustomobject]@{
        Ok      = $true
        Missing = $false
        Config  = $config
        Error   = $null
    }
}

function Export-CooldownConfig([string]$Path, $Config) {
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($entry in (Get-EntryList $Config.Entries)) {
        $row = New-Object System.Collections.Specialized.OrderedDictionary
        $row["id"] = $entry.Id
        if ($entry.Account) { $row["account"] = $entry.Account }
        $row["character"] = $entry.Character
        if ($entry.Realm) { $row["realm"] = $entry.Realm }
        $row["profession"] = $entry.Profession
        $row["cooldown"] = $entry.Cooldown
        $row["timer"] = $entry.TimerText
        $rows.Add($row)
    }

    $root = New-Object System.Collections.Specialized.OrderedDictionary
    $root["version"] = 1
    $root["remind_again_minutes"] = [int]$Config.RemindAgainMinutes
    $root["play_sound"] = [bool]$Config.PlaySound
    $root["start_with_windows"] = [bool]$Config.StartWithWindows
    if ($rows.Count -eq 0) {
        $root["cooldowns"] = @()
    } else {
        $root["cooldowns"] = $rows.ToArray()
    }

    $json = ConvertTo-Json -InputObject $root -Depth 6
    $json = Expand-JsonUnicode $json
    Write-Utf8File $Path ($json.Trim() + "`r`n")
}

function Expand-JsonUnicode([string]$Json) {
    return [regex]::Replace($Json, '\\u([0-9a-fA-F]{4})', {
        param($match)
        [string][char]([Convert]::ToInt32($match.Groups[1].Value, 16))
    })
}

function Write-Utf8File([string]$Path, [string]$Text) {
    $directory = Split-Path -Parent $Path
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory | Out-Null
    }
    $encoding = New-Object System.Text.UTF8Encoding $false
    $temp = "$Path.tmp"
    [System.IO.File]::WriteAllText($temp, $Text, $encoding)
    [System.IO.File]::Copy($temp, $Path, $true)
    [System.IO.File]::Delete($temp)
}

function Import-CooldownState([string]$Path) {
    $state = New-DefaultState
    if (-not (Test-Path -LiteralPath $Path)) { return $state }
    try {
        $raw = [System.IO.File]::ReadAllText($Path)
        $data = ConvertFrom-RelaxedJson $raw
    } catch {
        return $state
    }

    $state.SeenTrayHint = ConvertTo-BoolValue (Get-ObjectProperty $data "seenTrayHint") $false
    $window = Get-ObjectProperty $data "window"
    if ($null -ne $window) { $state.Window = $window }

    $timers = Get-ObjectProperty $data "timers"
    if ($null -eq $timers) { return $state }
    foreach ($prop in $timers.PSObject.Properties) {
        $ready = $null
        $notified = $null
        $readyText = Get-ObjectProperty $prop.Value "readyAt"
        $notifiedText = Get-ObjectProperty $prop.Value "lastNotifiedAt"
        if ($readyText) { $ready = [datetimeoffset]::Parse([string]$readyText) }
        if ($notifiedText) { $notified = [datetimeoffset]::Parse([string]$notifiedText) }
        $state.Timers[$prop.Name] = [pscustomobject]@{
            ReadyAt         = $ready
            LastNotifiedAt  = $notified
        }
    }
    return $state
}

function Export-CooldownState([string]$Path, $State) {
    $timers = New-Object System.Collections.Specialized.OrderedDictionary
    foreach ($key in $State.Timers.Keys) {
        $timer = $State.Timers[$key]
        $ready = $null
        $notified = $null
        if ($null -ne $timer.ReadyAt) { $ready = $timer.ReadyAt.ToString("o") }
        if ($null -ne $timer.LastNotifiedAt) { $notified = $timer.LastNotifiedAt.ToString("o") }
        $timers[$key] = [ordered]@{
            readyAt        = $ready
            lastNotifiedAt = $notified
        }
    }

    $window = $null
    if ($null -ne $State.Window) {
        $window = [ordered]@{
            left   = $State.Window.Left
            top    = $State.Window.Top
            width  = $State.Window.Width
            height = $State.Window.Height
        }
    }

    $root = [ordered]@{
        seenTrayHint = [bool]$State.SeenTrayHint
        window       = $window
        timers       = $timers
    }
    $json = ConvertTo-Json -InputObject $root -Depth 6
    Write-Utf8File $Path ($json.Trim() + "`r`n")
}

function Get-CooldownTimer($State, [string]$Id, [switch]$Create) {
    if ($State.Timers.ContainsKey($Id)) { return $State.Timers[$Id] }
    $timer = [pscustomobject]@{
        ReadyAt        = $null
        LastNotifiedAt = $null
    }
    if ($Create) { $State.Timers[$Id] = $timer }
    return $timer
}

function Sync-TimerState($State, $Config) {
    $valid = @{}
    foreach ($entry in (Get-EntryList $Config.Entries)) { $valid[$entry.Id] = $true }
    $stale = New-Object System.Collections.Generic.List[object]
    foreach ($key in $State.Timers.Keys) {
        if (-not $valid.ContainsKey([string]$key)) { $stale.Add($key) }
    }
    foreach ($key in $stale) { [void]$State.Timers.Remove($key) }
}

function Test-CooldownReady($Timer, [datetimeoffset]$Now) {
    if ($null -eq $Timer.ReadyAt) { return $true }
    return $Timer.ReadyAt -le $Now
}

function Get-CompletionReadyAt([datetimeoffset]$Now, [timespan]$Duration, [timespan]$Ago) {
    if ($Ago.Ticks -lt 0) { throw "Time ago cannot be negative." }
    return $Now.Subtract($Ago).Add($Duration)
}

function Get-ReadyAtFromRemaining([datetimeoffset]$Now, [timespan]$Remaining, [timespan]$Duration) {
    if ($Remaining.Ticks -lt 0) { throw "Time left cannot be negative." }
    if ($Remaining -gt $Duration) { throw "Time left cannot be longer than the cooldown." }
    return $Now.Add($Remaining)
}

function Test-NotificationDue($Timer, [datetimeoffset]$Now, [int]$RemindMinutes) {
    if (-not (Test-CooldownReady $Timer $Now)) { return $false }
    if ($null -eq $Timer.LastNotifiedAt) { return $true }
    if ($RemindMinutes -le 0) { return $false }
    return (($Now - $Timer.LastNotifiedAt) -ge [timespan]::FromMinutes($RemindMinutes))
}

function Get-FixedCooldownTypes {
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($spec in @(
        @{ Profession = "Alchemy"; Cooldown = "Transmute Arcanite"; Timer = "48h" }
        @{ Profession = "Tailoring"; Cooldown = "Mooncloth"; Timer = "95h" }
        @{ Profession = "Leatherworking"; Cooldown = "Salt Shaker"; Timer = "71h" }
    )) {
        $duration = Parse-Duration $spec.Timer
        $list.Add([pscustomobject]@{
            Profession = $spec.Profession
            Cooldown   = $spec.Cooldown
            TimerText  = (Format-TimerText $duration)
            Duration   = $duration
        })
    }
    return ,$list
}

function Get-CharacterDialogOutcome($Dialog) {
    if ($null -eq $Dialog) { throw "Character dialog is not open." }
    $names = New-Object System.Collections.Generic.List[string]
    foreach ($name in @($Dialog.Checks.Keys)) {
        $box = $Dialog.Checks[$name]
        if ($null -ne $box -and $box.IsChecked -eq $true) { $names.Add([string]$name) }
    }
    $character = [string]$Dialog.Character.Text
    if (-not $character.Trim()) { throw "Enter the character name." }
    if ($names.Count -eq 0) { throw "Choose at least one cooldown." }
    return [pscustomobject]@{
        Action        = "save"
        Account       = ([string]$Dialog.Account.Text).Trim()
        Character     = $character.Trim()
        Realm         = ([string]$Dialog.Realm.Text).Trim()
        OriginalKey   = [string]$Dialog.OriginalKey
        CooldownNames = $names.ToArray()
    }
}

function Set-CharacterCooldowns {
    param(
        $Config,
        [string]$Account,
        [string]$Character,
        [string]$Realm,
        [string[]]$CooldownNames,
        [string]$OriginalKey
    )
    $Account = $Account.Trim()
    $Character = $Character.Trim()
    $Realm = $Realm.Trim()
    if (-not $Character) { throw "Enter the character name." }

    $wanted = @{}
    foreach ($name in @($CooldownNames)) {
        if ($name) { $wanted[$name.Trim().ToLowerInvariant()] = $true }
    }
    if ($wanted.Count -eq 0) { throw "Choose at least one cooldown." }

    $types = Get-FixedCooldownTypes
    $known = @{}
    foreach ($type in $types) { $known[$type.Cooldown.ToLowerInvariant()] = $type }
    foreach ($key in @($wanted.Keys)) {
        if (-not $known.ContainsKey($key)) { throw "Unknown cooldown." }
    }

    $probe = [pscustomobject]@{ Account = $Account; Character = $Character; Realm = $Realm }
    $matchKey = $OriginalKey
    if (-not $matchKey) { $matchKey = Get-IdentityKey $probe }

    $entries = Get-EntryList $Config.Entries
    $existingByName = @{}
    $mineIds = @{}
    foreach ($entry in $entries) {
        if ((Get-IdentityKey $entry) -eq $matchKey) {
            $existingByName[$entry.Cooldown.Trim().ToLowerInvariant()] = $entry
            $mineIds[$entry.Id] = $true
        }
    }

    $block = New-Object System.Collections.Generic.List[object]
    $newIds = New-Object System.Collections.Generic.List[string]
    foreach ($type in $types) {
        $key = $type.Cooldown.ToLowerInvariant()
        if (-not $wanted.ContainsKey($key)) { continue }
        if ($existingByName.ContainsKey($key)) {
            $entry = $existingByName[$key]
            $entry.Account = $Account
            $entry.Character = $Character
            $entry.Realm = $Realm
            $entry.Profession = $type.Profession
            $entry.TimerText = $type.TimerText
            $entry.Duration = $type.Duration
            $block.Add($entry)
        } else {
            $id = New-CooldownId $entries $Account $Character $type.Profession $type.Cooldown
            $created = New-CooldownEntry $id $Account $Character $Realm $type.Profession $type.Cooldown $type.TimerText $type.Duration
            $block.Add($created)
            $newIds.Add($id)
            $mineIds[$id] = $true
            $entries.Add($created)
        }
    }

    $result = New-Object System.Collections.Generic.List[object]
    $inserted = $false
    foreach ($entry in $entries) {
        if ($mineIds.ContainsKey($entry.Id)) {
            if (-not $inserted) {
                foreach ($item in $block) { $result.Add($item) }
                $inserted = $true
            }
            continue
        }
        $result.Add($entry)
    }
    if (-not $inserted) {
        foreach ($item in $block) { $result.Add($item) }
    }

    if ($result.Count -eq 0) { $Config.Entries = @() }
    else { $Config.Entries = $result.ToArray() }
    return ,$newIds
}

function Remove-CharacterEntries($Config, [string]$IdentityKey) {
    $kept = New-Object System.Collections.Generic.List[object]
    foreach ($entry in (Get-EntryList $Config.Entries)) {
        if ((Get-IdentityKey $entry) -ne $IdentityKey) { $kept.Add($entry) }
    }
    if ($kept.Count -eq 0) { $Config.Entries = @() }
    else { $Config.Entries = $kept.ToArray() }
}

function Update-CooldownEntry {
    param(
        $Config,
        [string]$Id,
        [string]$Account,
        [string]$Character,
        [string]$Realm,
        [string]$Profession,
        [string]$CooldownName,
        [string]$TimerText,
        [bool]$ApplyToSiblings
    )
    $Account = $Account.Trim()
    $Character = $Character.Trim()
    $Realm = $Realm.Trim()
    $Profession = $Profession.Trim()
    $CooldownName = $CooldownName.Trim()
    if (-not $Profession) { throw "Enter the profession." }
    if (-not $CooldownName) { throw "Enter the cooldown name." }
    $duration = Parse-Duration $TimerText
    $normalized = Format-TimerText $duration

    $entries = Get-EntryList $Config.Entries
    $existing = $null
    foreach ($entry in $entries) {
        if ($entry.Id -eq $Id) { $existing = $entry; break }
    }

    if ($existing -and $ApplyToSiblings) {
        $oldKey = Get-IdentityKey $existing
        foreach ($entry in $entries) {
            if ((Get-IdentityKey $entry) -eq $oldKey) {
                $entry.Account = $Account
                $entry.Character = $Character
                $entry.Realm = $Realm
            }
        }
    }

    if ($existing) {
        $existing.Account = $Account
        $existing.Character = $Character
        $existing.Realm = $Realm
        $existing.Profession = $Profession
        $existing.Cooldown = $CooldownName
        $existing.TimerText = $normalized
        $existing.Duration = $duration
    } else {
        $newId = New-CooldownId $entries $Account $Character $Profession $CooldownName
        $entries.Add((New-CooldownEntry $newId $Account $Character $Realm $Profession $CooldownName $normalized $duration))
    }

    if ($entries.Count -eq 0) { $Config.Entries = @() }
    else { $Config.Entries = $entries.ToArray() }
}

function Remove-CooldownEntry($Config, [string]$Id) {
    $entries = Get-EntryList $Config.Entries
    $kept = New-Object System.Collections.Generic.List[object]
    foreach ($entry in $entries) {
        if ($entry.Id -ne $Id) { $kept.Add($entry) }
    }
    if ($kept.Count -eq 0) { $Config.Entries = @() }
    else { $Config.Entries = $kept.ToArray() }
}

function Find-CooldownEntry($Config, [string]$Id) {
    foreach ($entry in (Get-EntryList $Config.Entries)) {
        if ($entry.Id -eq $Id) { return $entry }
    }
    return $null
}

function Get-SoonestCooldown($Entries, $State, [datetimeoffset]$Now) {
    $best = $null
    $bestAt = $null
    foreach ($entry in (Get-EntryList $Entries)) {
        $timer = Get-CooldownTimer $State $entry.Id
        if ($null -eq $timer.ReadyAt) { continue }
        if ($timer.ReadyAt -le $Now) { continue }
        if ($null -eq $bestAt -or $timer.ReadyAt -lt $bestAt) {
            $best = $entry
            $bestAt = $timer.ReadyAt
        }
    }
    if ($null -eq $best) { return $null }
    return [pscustomobject]@{ Entry = $best; ReadyAt = $bestAt }
}
