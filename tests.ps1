$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "logic.ps1")

$failures = New-Object System.Collections.Generic.List[string]

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { $script:failures.Add($Message) }
}

function Assert-Equal($Actual, $Expected, [string]$Message) {
    if ("$Actual" -ne "$Expected") {
        $script:failures.Add("$Message`n  expected: $Expected`n  actual:   $Actual")
    }
}

$cases = @(
    , @("20h", 1200)
    , @("20H", 1200)
    , @("20", 1200)
    , @("1d", 1440)
    , @("7d", 10080)
    , @("1w", 10080)
    , @("1d12h", 2160)
    , @("90m", 90)
    , @("1h30m", 90)
    , @("2.5h", 150)
)
foreach ($case in $cases) {
    $parsed = Parse-Duration $case[0]
    Assert-Equal ([int][Math]::Round($parsed.TotalMinutes)) $case[1] "parse $($case[0])"
}
Assert-Equal ([int](Parse-Duration 20).TotalHours) 20 "parse numeric hours"

$threw = $false
try { Parse-Duration "soon" } catch { $threw = $true }
Assert-True $threw "invalid duration should fail"

Assert-Equal (Format-TimerText (Parse-Duration "20h")) "20h" "format 20h"
Assert-Equal (Format-TimerText (Parse-Duration "90m")) "1h30m" "format 90m"
Assert-Equal (Format-TimerText (Parse-Duration "7d")) "7d" "format 7d"
Assert-Equal (Format-TimerText (Parse-Duration "48h")) "48h" "format 48h"
Assert-Equal (Format-TimerText (Parse-Duration "71h")) "71h" "format 71h"
Assert-Equal (Format-TimerText (Parse-Duration "95h")) "95h" "format 95h"
Assert-Equal (Format-Remaining ([timespan]::FromHours(-1))) "Ready" "negative remaining"
Assert-Equal (Format-Remaining ([timespan]::FromHours(26))) "1d 2h 00m" "26h remaining"

$now = [datetimeoffset]::Parse("2026-12-11T12:00:00-06:00")
$readyAt = Get-CompletionReadyAt $now (Parse-Duration "20h") ([timespan]::Zero)
Assert-Equal $readyAt.ToString("o") $now.AddHours(20).ToString("o") "done now adds 20h"

$earlier = Get-CompletionReadyAt $now (Parse-Duration "20h") ([timespan]::FromHours(6))
Assert-Equal $earlier.ToString("o") $now.AddHours(14).ToString("o") "done 6h ago"
$left = Get-ReadyAtFromRemaining $now ([timespan]::FromHours(20)) (Parse-Duration "48h")
Assert-Equal $left.ToString("o") $now.AddHours(20).ToString("o") "20h left on a 48h cooldown"
$readyNow = Get-ReadyAtFromRemaining $now ([timespan]::Zero) (Parse-Duration "48h")
Assert-Equal $readyNow.ToString("o") $now.ToString("o") "no time left is ready"
$tooLong = $false
try { Get-ReadyAtFromRemaining $now ([timespan]::FromHours(49)) (Parse-Duration "48h") } catch { $tooLong = $true }
Assert-True $tooLong "time left cannot exceed the cooldown"

$cooling = [pscustomobject]@{ ReadyAt = $now.AddHours(2); LastNotifiedAt = $null }
$ready = [pscustomobject]@{ ReadyAt = $null; LastNotifiedAt = $null }
$expired = [pscustomobject]@{ ReadyAt = $now.AddHours(-1); LastNotifiedAt = $null }
Assert-True (-not (Test-CooldownReady $cooling $now)) "future timer is cooling"
Assert-True (Test-CooldownReady $ready $now) "missing ready time is ready"
Assert-True (Test-CooldownReady $expired $now) "past ready time is ready"
Assert-True (Test-NotificationDue $expired $now 60) "first ready alert is due"
$expired.LastNotifiedAt = $now
Assert-True (-not (Test-NotificationDue $expired $now.AddMinutes(30) 60)) "repeat waits"
Assert-True (Test-NotificationDue $expired $now.AddMinutes(60) 60) "repeat fires at the interval"
Assert-True (-not (Test-NotificationDue $expired $now.AddHours(5) 0)) "zero remind alerts only once"
Assert-True (-not (Test-NotificationDue $cooling $now 60)) "cooling timer does not alert"

$temp = Join-Path ([System.IO.Path]::GetTempPath()) ("wow-cd-" + [guid]::NewGuid().ToString("n"))
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    $configPath = Join-Path $temp "config.json"
    $commented = @'
{
  // across accounts
  "remind_again_minutes": 30,
  "play_sound": false,
  "start_with_windows": true,
  "cooldowns": [
    {
      "account": "Account 1",
      "character": "Thrall",
      "realm": "Area 52",
      "profession": "Alchemy",
      "cooldown": "Transmute",
      "timer": "20h",
    },
    {
      "account": "Account 2",
      "character": "Jaina",
      "profession": "Tailoring",
      "name": "Hexweave",
      "duration": "7d"
    }
  ]
}
'@
    [System.IO.File]::WriteAllText($configPath, $commented)
    $loaded = Import-CooldownConfig $configPath
    Assert-True $loaded.Ok "commented config loads"
    Assert-Equal $loaded.Config.RemindAgainMinutes 30 "remind setting"
    Assert-True (-not $loaded.Config.PlaySound) "sound setting"
    Assert-True $loaded.Config.StartWithWindows "startup setting"
    Assert-Equal @($loaded.Config.Entries).Count 2 "two entries"
    Assert-Equal $loaded.Config.Entries[0].Account "Account 1" "first account"
    Assert-Equal $loaded.Config.Entries[1].Account "Account 2" "second account"
    Assert-Equal $loaded.Config.Entries[1].Cooldown "Hexweave" "name alias"
    Assert-Equal $loaded.Config.Entries[0].TimerText "20h" "normalized timer"

    $nestedPath = Join-Path $temp "nested.json"
    @'
{ "characters": [ { "account": "Alt", "name": "Valeera", "cooldowns": [ { "profession": "Leatherworking", "name": "Brilliant Spellthread", "duration": "3d" } ] } ] }
'@ | Set-Content -LiteralPath $nestedPath -Encoding UTF8
    $nested = Import-CooldownConfig $nestedPath
    Assert-True $nested.Ok "nested config loads"
    Assert-Equal $nested.Config.Entries[0].Character "Valeera" "nested character"
    Assert-Equal $nested.Config.Entries[0].Cooldown "Brilliant Spellthread" "nested cooldown"
    Assert-Equal $nested.Config.Entries[0].TimerText "72h" "nested timer"

    $badPath = Join-Path $temp "bad.json"
    "{ this is not json" | Set-Content -LiteralPath $badPath -Encoding ASCII
    $bad = Import-CooldownConfig $badPath
    Assert-True (-not $bad.Ok) "broken json is not ok"
    Assert-True ($null -eq $bad.Config) "broken json does not invent a config"

    $state = New-DefaultState
    $id = $loaded.Config.Entries[0].Id
    $timer = Get-CooldownTimer $state $id -Create
    $timer.ReadyAt = Get-CompletionReadyAt $now (Parse-Duration "20h") ([timespan]::FromHours(2))
    $statePath = Join-Path $temp "state.json"
    Export-CooldownState $statePath $state
    $restored = Import-CooldownState $statePath
    $again = Get-CooldownTimer $restored $id
    Assert-Equal $again.ReadyAt.ToString("o") $timer.ReadyAt.ToString("o") "state round trip"

    Export-CooldownConfig $configPath $loaded.Config
    $saved = Import-CooldownConfig $configPath
    Assert-Equal @($saved.Config.Entries).Count 2 "saved config keeps both accounts"
    Assert-Equal $saved.Config.Entries[0].Id $loaded.Config.Entries[0].Id "id stable after save"
    $rawSaved = [System.IO.File]::ReadAllText($configPath)
    Assert-True ($rawSaved -match '"account": "Account 2"' -or $rawSaved -match '"account":  "Account 2"') "account 2 written"

    Update-CooldownEntry $saved.Config $saved.Config.Entries[0].Id "Account 1" "Thrall" "Area 52" "Alchemy" "Living Steel" "24h" $true
    Assert-Equal (Find-CooldownEntry $saved.Config $saved.Config.Entries[0].Id).Cooldown "Living Steel" "edit keeps id"
    Assert-Equal (Find-CooldownEntry $saved.Config $saved.Config.Entries[0].Id).TimerText "24h" "edit timer"

    Update-CooldownEntry $saved.Config "" "Account 9" "Newalt" "" "Enchanting" "Shard" "20h" $false
    Assert-Equal @($saved.Config.Entries).Count 3 "add entry"
    $groups = Group-CooldownEntries $saved.Config.Entries
    Assert-Equal $groups.Count 3 "three characters"
    Assert-Equal $groups[0].Account "Account 1" "group order"

    $thrallId = $saved.Config.Entries[0].Id
    Update-CooldownEntry $saved.Config $thrallId "Renamed Account" "Go'el" "Area 52" "Alchemy" "Living Steel" "24h" $true
    Assert-Equal (Find-CooldownEntry $saved.Config $thrallId).Character "Go'el" "rename character"
    Assert-Equal (Find-CooldownEntry $saved.Config $thrallId).Account "Renamed Account" "rename account"

    Remove-CooldownEntry $saved.Config $thrallId
    Assert-True ($null -eq (Find-CooldownEntry $saved.Config $thrallId)) "removed"
    Sync-TimerState $restored $saved.Config
    Assert-True (-not $restored.Timers.ContainsKey($thrallId)) "removed timer is pruned"
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}

$dialogFields = [pscustomobject]@{
    Account     = [pscustomobject]@{ Text = "Account 1" }
    Character   = [pscustomobject]@{ Text = "First" }
    Realm       = [pscustomobject]@{ Text = "" }
    OriginalKey = ""
    Checks      = @{
        "Salt Shaker"       = [pscustomobject]@{ IsChecked = $true }
        "Transmute Arcanite" = [pscustomobject]@{ IsChecked = $true }
        "Mooncloth"         = [pscustomobject]@{ IsChecked = $false }
    }
}
$picked = Get-CharacterDialogOutcome $dialogFields
Assert-Equal $picked.Character "First" "dialog keeps the character"
Assert-Equal @($picked.CooldownNames).Count 2 "dialog keeps the ticked cooldowns"
$savedFromDialog = New-DefaultConfig
Set-CharacterCooldowns $savedFromDialog $picked.Account $picked.Character $picked.Realm $picked.CooldownNames $picked.OriginalKey | Out-Null
Assert-Equal @($savedFromDialog.Entries).Count 2 "saved character shows up"

$roster = New-DefaultConfig
Set-CharacterCooldowns $roster "Account 1" "First" "" @("Salt Shaker", "Transmute Arcanite") "" | Out-Null
Set-CharacterCooldowns $roster "Account 1" "Second" "" @("Transmute Arcanite", "Mooncloth") "" | Out-Null
Set-CharacterCooldowns $roster "Account 2" "Third" "" @("Transmute Arcanite", "Mooncloth") "" | Out-Null
Set-CharacterCooldowns $roster "Account 2" "Fourth" "" @("Mooncloth") "" | Out-Null
Assert-Equal @($roster.Entries).Count 7 "four characters with their own cooldowns"
$first = @($roster.Entries | Where-Object { $_.Character -eq "First" })
Assert-Equal $first.Count 2 "first character has two cooldowns"
Assert-Equal $first[0].Cooldown "Transmute Arcanite" "fixed order starts with arcanite"
Assert-Equal $first[0].TimerText "48h" "arcanite stays 48h"
Assert-Equal $first[1].Cooldown "Salt Shaker" "salt shaker on the first character"
Assert-Equal $first[1].TimerText "71h" "salt shaker stays 71h"
$arcanite = @($roster.Entries | Where-Object { $_.Cooldown -eq "Transmute Arcanite" })
Assert-Equal $arcanite.Count 3 "arcanite is tracked separately per character"
Assert-True ($arcanite[0].Id -ne $arcanite[1].Id -and $arcanite[1].Id -ne $arcanite[2].Id) "each arcanite timer has its own id"
$keptId = $first[0].Id
Set-CharacterCooldowns $roster "Account 1" "First" "" @("Transmute Arcanite") (Get-IdentityKey $first[0]) | Out-Null
$still = Find-CooldownEntry $roster $keptId
Assert-Equal $still.Cooldown "Transmute Arcanite" "removing salt shaker keeps arcanite"
Assert-Equal @($roster.Entries | Where-Object { $_.Character -eq "First" }).Count 1 "first character now has one cooldown"
Set-CharacterCooldowns $roster "Account 1" "Renamed" "Realm" @("Transmute Arcanite") (Get-IdentityKey $still) | Out-Null
Assert-Equal (Find-CooldownEntry $roster $keptId).Character "Renamed" "rename keeps the running timer"
Assert-Equal (Get-CooldownWho (Find-CooldownEntry $roster $keptId)) "Renamed (Account 1) - Transmute Arcanite" "label includes the character"

if ($failures.Count -gt 0) {
    Write-Output ("FAILED {0}" -f $failures.Count)
    $failures | ForEach-Object { Write-Output $_; Write-Output "" }
    exit 1
}

Write-Output "OK"
exit 0
