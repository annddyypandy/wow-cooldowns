param([switch]$Open)

$ErrorActionPreference = "Stop"
$root = $PSScriptRoot
if (-not $root.EndsWith("\")) { $root = $root + "\" }
$dataRoot = Split-Path $root -Parent
$port = 8734

$localPrefixes = @("http://localhost:$port/", "http://127.0.0.1:$port/")
$phonePrefixes = @()
try {
    $addresses = [System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName()) |
        Where-Object { $_.AddressFamily -eq "InterNetwork" -and $_.ToString() -notlike "127.*" }
    foreach ($addr in $addresses) { $phonePrefixes += "http://$($addr):$port/" }
} catch {}

function Start-Listener([string[]]$PrefixList) {
    $started = New-Object System.Net.HttpListener
    foreach ($prefix in $PrefixList) { $started.Prefixes.Add($prefix) }
    $started.Start()
    return $started
}

$listener = $null
if ($phonePrefixes.Count -gt 0) {
    try { $listener = Start-Listener ($localPrefixes + $phonePrefixes) } catch { $listener = $null }
}
if ($null -eq $listener) {
    try { $listener = Start-Listener $localPrefixes } catch {
        Write-Output "Port $port is already in use. Close the other Cooldowns page server and try again."
        exit 1
    }
}

function Get-SnapshotJson {
    $configPath = Join-Path $dataRoot "config.json"
    $statePath = Join-Path $dataRoot "state.json"
    $config = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $saved = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $entries = New-Object System.Collections.Generic.List[object]
    foreach ($row in @($config.cooldowns)) {
        if ($null -eq $row) { continue }
        $realm = ""
        if ($row.PSObject.Properties["realm"]) { $realm = [string]$row.realm }
        $entries.Add([pscustomobject]@{
            id         = [string]$row.id
            account    = [string]$row.account
            character  = [string]$row.character
            realm      = $realm
            profession = [string]$row.profession
            cooldown   = [string]$row.cooldown
            timer      = [string]$row.timer
        })
    }
    $timers = @{}
    if ($saved.timers) {
        foreach ($prop in $saved.timers.PSObject.Properties) {
            $timers[$prop.Name] = @{
                readyAt        = $prop.Value.readyAt
                lastNotifiedAt = $prop.Value.lastNotifiedAt
            }
        }
    }
    $snapshot = [pscustomobject]@{
        remindAgainMinutes = [int]$config.remind_again_minutes
        playSound          = [bool]$config.play_sound
        entries            = $entries.ToArray()
        timers             = $timers
    }
    return ($snapshot | ConvertTo-Json -Depth 6 -Compress)
}

function Get-ContentType([string]$Path) {
    switch ([System.IO.Path]::GetExtension($Path).ToLowerInvariant()) {
        ".html" { return "text/html; charset=utf-8" }
        ".css" { return "text/css; charset=utf-8" }
        ".js" { return "text/javascript; charset=utf-8" }
        ".webmanifest" { return "application/manifest+json; charset=utf-8" }
        ".png" { return "image/png" }
        ".svg" { return "image/svg+xml" }
        default { return "application/octet-stream" }
    }
}

Write-Output "WoW Profession Cooldowns:"
foreach ($prefix in $listener.Prefixes) { Write-Output ("  " + $prefix) }
if ($Open) { Start-Process "http://localhost:$port/" }

try {
    while ($listener.IsListening) {
        $context = $listener.GetContext()
        $request = $context.Request
        $response = $context.Response
        try {
            $path = $request.Url.AbsolutePath
            if ($path -eq "/api/snapshot") {
                $json = Get-SnapshotJson
                $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
                $response.ContentType = "application/json; charset=utf-8"
                $response.StatusCode = 200
                $response.OutputStream.Write($bytes, 0, $bytes.Length)
                continue
            }
            $relative = [Uri]::UnescapeDataString($path.TrimStart("/"))
            if ([string]::IsNullOrWhiteSpace($relative)) { $relative = "index.html" }
            $relative = $relative -replace "/", "\"
            $full = [System.IO.Path]::GetFullPath((Join-Path $root $relative))
            if (-not $full.StartsWith($root) -or -not (Test-Path -LiteralPath $full -PathType Leaf)) {
                $response.StatusCode = 404
                continue
            }
            $bytes = [System.IO.File]::ReadAllBytes($full)
            $response.ContentType = Get-ContentType $full
            $response.StatusCode = 200
            $response.OutputStream.Write($bytes, 0, $bytes.Length)
        } catch {
            $response.StatusCode = 500
            $message = [System.Text.Encoding]::UTF8.GetBytes($_.Exception.Message)
            $response.OutputStream.Write($message, 0, $message.Length)
        } finally {
            $response.Close()
        }
    }
} finally {
    $listener.Stop()
}
