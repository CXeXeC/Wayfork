param([string]$New, [string]$Old, [string]$Call, [string]$Root)
$ErrorActionPreference = 'Continue'
$run = 'C:\ProgramData\Wayfork\run'
$install = 'C:\Program Files\Wayfork'
$client = "$install\pipecall.exe"
$script:bad = 0
function Say($text) { Write-Host "SMOKE $text" }
function Check($name, $ok, $detail) {
    if (-not $ok) { $script:bad++ }
    Say "$(if ($ok) { 'ok  ' } else { 'FAIL' }) $name  [$detail]"
}
function Ask($method, $params) {
    if ($null -eq $params) { return (& $client $method | ConvertFrom-Json) }
    $file = New-TemporaryFile
    [IO.File]::WriteAllText($file, ($params | ConvertTo-Json -Compress -Depth 5))
    $out = & $client $method "@$file"
    try { return ($out | ConvertFrom-Json) } catch { Say "raw: $out"; return $null }
}
function Sidecar { try { Get-Content "$run\block-ads.json" -Raw | ConvertFrom-Json } catch { $null } }
# Makes the list look as if it was checked three days ago (and, if asked, an old version).
function Age([string]$version) {
    $s = Sidecar
    $s | Add-Member -Force checkedAt '2026-12-20T00:00:00Z'
    if ($version) { $s | Add-Member -Force version $version }
    [IO.File]::WriteAllText("$run\block-ads.json", ($s | ConvertTo-Json -Compress))
}
function WaitFor([scriptblock]$what, $seconds = 130) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) { if (& $what) { return $true }; Start-Sleep -Milliseconds 500 }
    return $false
}
# A client that stays connected, as the app does, and has switched the daily update on
# (and, if asked, off again). Returns once the service has answered.
function Start-Client([switch]$offAgain) {
    [IO.File]::WriteAllText("$env:TEMP\on.json", '{"enabled":true}')
    [IO.File]::WriteAllText("$env:TEMP\off.json", '{"enabled":false}')
    $list = "-hold setBlockListDaily @$env:TEMP\on.json"; $answers = 1
    if ($offAgain) { $list += " setBlockListDaily @$env:TEMP\off.json"; $answers = 2 }
    $script:said = "$env:TEMP\client-$([guid]::NewGuid()).txt"
    $p = Start-Process $client -ArgumentList $list -PassThru -NoNewWindow -RedirectStandardOutput $script:said
    $null = WaitFor { @(Get-Content $script:said -ErrorAction SilentlyContinue).Count -ge $answers } 90
    return $p
}
function Aged { (Get-Content "$run\block-ads.json" -Raw) -match '2026-12-20T00:00:00' }
function Installer($path, $arguments) {
    $p = Start-Process $path -ArgumentList $arguments -PassThru -Wait
    return $p.ExitCode
}
$web = 'https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/light-onlydomains.txt'

Say '--- 1 install 0.15.2, own web list in it, daily update on'
$code = Installer $Old '/quiet /norestart'
Check 'install 0.15.2' ($code -eq 0 -and (Get-Service Wayfork).Status -eq 'Running') "exit $code"
Copy-Item $Call $client
$r = Ask 'setCustomBlockList' @{ source = $web; text = "one.example.com`ntwo.example.com" }
Check 'own list set in 0.15.2' ($r.changed -and $r.status.entries -eq 2) ($r | ConvertTo-Json -Compress)
$null = Ask 'setBlockListDaily' @{ enabled = $true }
Check '0.15.2 left its marker' (Test-Path "$run\block-ads.daily") ''

Say '--- 2 install 0.15.3 over it'
$code = Installer $New '/quiet /norestart'
Check 'install 0.15.3 over 0.15.2' ($code -eq 0 -and (Get-Service Wayfork).Status -eq 'Running') "exit $code"
if (-not (Test-Path $client)) { Copy-Item $Call $client }
$i = Ask 'getInfo'
Check 'version' ($i.version -eq '0.15.3') $i.version
$r = Ask 'getBlockList'
Check 'own list survived the upgrade' ($r.source -eq $web -and $r.entries -eq 2) ($r | ConvertTo-Json -Compress)

Say '--- 3 the service alone, as after a reboot without the app'
Stop-Service Wayfork; Age; Start-Service Wayfork; Start-Sleep 90
Check 'service alone updates nothing' ((Aged) -and (Sidecar).entries -eq 2) "$((Sidecar).checkedAt), $((Sidecar).entries) entries"

Say '--- 4 own web list while a client is connected, Wayfork Off'
$app = Start-Client
Check 'due at the start: updated at once' ((Sidecar).entries -gt 50000 -and (Sidecar).source -eq $web) (Get-Content $said)
Age; $t = Get-Date
$ok = WaitFor { -not (Aged) } 90
Check 'updated again in the background' ($ok -and -not $app.HasExited) "after $([int]((Get-Date) - $t).TotalSeconds) s"
$app | Stop-Process -Force
$app = Start-Client; Age; $app | Stop-Process -Force; Start-Sleep 90
Check 'client gone: no update any more' (Aged) "$((Sidecar).checkedAt)"

Say '--- 5 standard list, switch off'
foreach ($try in 1..3) { $r = Ask 'updateBlockList'; if (-not $r.error) { break }; Say "  again: $($r.error)"; Start-Sleep 20 }
Check 'back to standard, by hand' ($r.status.entries -gt 60000 -and -not $r.status.source -and -not $r.error) ($r | ConvertTo-Json -Compress)
Age '202001010000'
$app = Start-Client
Check 'standard list updated at once' ((Sidecar).version -gt '202612010000' -and (Sidecar).entries -gt 60000) (Get-Content $said)
Age '202001010000'
$ok = WaitFor { (Sidecar).version -gt '202612010000' } 90
Check 'standard list updated in the background' $ok "$((Sidecar).version)"
$app | Stop-Process -Force
$app = Start-Client -offAgain; Age; Start-Sleep 90
Check 'no update while switched off' ((Aged) -and -not $app.HasExited) "$((Sidecar).checkedAt)"
$app | Stop-Process -Force

Say '--- 6 no internet'
$hosts = 'C:\Windows\System32\drivers\etc\hosts'; $before = Get-Content $hosts -Raw
Add-Content $hosts "`n127.0.0.1 raw.githubusercontent.com"; ipconfig /flushdns | Out-Null
$r = Ask 'setBlockListDaily' @{ enabled = $true }
Check 'failure keeps the list' ($r.error -and -not $r.changed -and $r.status.entries -gt 60000) ($r | ConvertTo-Json -Compress)
[IO.File]::WriteAllText($hosts, $before); ipconfig /flushdns | Out-Null
$r = Ask 'setBlockListDaily' @{ enabled = $true }
Check 'works again' (-not $r.error -and $r.status.checkedAt -gt (Get-Date).AddMinutes(-5).ToUniversalTime()) ($r | ConvertTo-Json -Compress)

Say '--- 7 sources the service must not open'
foreach ($source in 'C:\Windows\System32\drivers\etc\hosts', '\\127.0.0.1\C$\list.txt') {
    $null = Ask 'setCustomBlockList' @{ source = $source; text = 'one.example.com' }; Age
    $r = Ask 'setBlockListDaily' @{ enabled = $true }
    Check "file is not read: $source" (-not $r.error -and -not $r.changed -and $r.status.entries -eq 1) ($r | ConvertTo-Json -Compress)
}
foreach ($source in 'https://127.0.0.1/l', 'https://192.168.1.1/l', 'https://[::1]/l', 'https://localtest.me/l', 'https://nas.local/l', 'https://expired.badssl.com/', 'https://no-such-name.invalid/l', 'https://github.com/no/such/page/404', 'https://github.com/') {
    $null = Ask 'setCustomBlockList' @{ source = $source; text = 'one.example.com' }; Age
    $r = Ask 'setBlockListDaily' @{ enabled = $true }
    Check "refused: $source" ($r.error -and -not $r.changed -and $r.status.entries -eq 1) $r.error
}

Say '--- 8 at the same time'
$null = Ask 'updateBlockList'; Age '202001010000'
$jobs = foreach ($m in 'updateBlockList', 'updateBlockList', 'stop', 'updateBlockList', 'stop') { Start-Job { & $args[0] $args[1] } -ArgumentList $client, $m }
$jobs += Start-Job { & $args[0] 'setBlockListDaily' '{\"enabled\":true}' } -ArgumentList $client
$out = $jobs | Wait-Job -Timeout 120 | Receive-Job
$out | ForEach-Object { Say "  $_" }
Check 'parallel updates and Turn Off' (($out -join '') -notmatch '"error"' -and (Sidecar).entries -gt 60000) "$((Sidecar).version)"
Check 'no working files left' (@(Get-ChildItem $run -Filter 'block-ads.*' | Where-Object Name -ne 'block-ads.daily').Count -eq 2) ((Get-ChildItem $run -Filter 'block-ads.*').Name -join ', ')

Say '--- 9 sing-box takes a new list without a restart'
$config = @{
    log = @{ level = 'info' }
    inbounds = @(@{ type = 'mixed'; tag = 'in'; listen = '127.0.0.1'; listen_port = 18080 })
    outbounds = @(@{ type = 'direct'; tag = 'direct' })
    route = @{ rule_set = @(@{ type = 'local'; tag = 'block-ads'; format = 'binary'; path = "$run\block-ads.srs" })
        rules = @(@{ rule_set = 'block-ads'; action = 'reject' }); final = 'direct' }
}
$null = Ask 'setCustomBlockList' @{ source = 'C:\a'; text = 'example.org' }
[IO.File]::WriteAllText("$env:TEMP\sb.json", ($config | ConvertTo-Json -Depth 8))
$sb = Start-Process "$install\bin\sing-box.exe" -ArgumentList "run -c $env:TEMP\sb.json" -PassThru -RedirectStandardError "$env:TEMP\sb.log" -NoNewWindow
Start-Sleep 4
function Opens($site) { curl.exe -s -o NUL -m 15 -x http://127.0.0.1:18080 "https://$site/"; return $LASTEXITCODE -eq 0 }
Check 'blocked by the first list' (-not (Opens 'example.org') -and (Opens 'example.com')) ''
$r = Ask 'setCustomBlockList' @{ source = 'C:\a'; text = 'example.com' }
Start-Sleep 5
Check 'blocked by the second list' ((Opens 'example.org') -and -not (Opens 'example.com') -and -not $r.error) ($r.error)
Check 'same sing-box process' (-not $sb.HasExited) $sb.Id
$sb | Stop-Process -Force; Get-Content "$env:TEMP\sb.log" | Select-String -Pattern 'rule|error|reload' | Select-Object -Last 8 | ForEach-Object { Say "  $_" }

Say '--- 10 the real app tells the service'
$null = Ask 'updateBlockList'
$store = (Get-Content "$Root\fixtures\singbox\block-list\input.json" -Raw | ConvertFrom-Json).store
$store.tunnels = @(); $store.PSObject.Properties.Remove('defaultTunnelID')
$store.lists = @($store.lists | Where-Object { $_.target -eq 'direct' })
$store.rules = @($store.rules | Where-Object { $_.listID -eq $store.lists[0].id })
$store.settings.connectOnLaunch = $true
New-Item -ItemType Directory -Force "$env:LOCALAPPDATA\Wayfork" | Out-Null
[IO.File]::WriteAllText("$env:LOCALAPPDATA\Wayfork\store.json", ($store | ConvertTo-Json -Depth 12))
Age '202001010000'
$n = @(Get-Content 'C:\ProgramData\Wayfork\logs\daemon.log').Count
# Whatever happens to the network of this machine, it comes back.
$guard = Start-Process powershell -ArgumentList '-Command "Start-Sleep 480; Stop-Service Wayfork -Force; Stop-Process -Name sing-box,wayfork -Force"' -PassThru
$app = Start-Process "$install\wayfork.exe" -PassThru
$ok = WaitFor { (Sidecar).version -gt '202612010000' } 60
Check 'app start switches the daily update on, which runs' $ok "$((Sidecar).version), app alive $(-not $app.HasExited)"
$ok = WaitFor { (Ask 'getStatus').engine.running -or (Get-Process sing-box -ErrorAction SilentlyContinue) } 40
Start-Sleep 8
Say "status: $(Ask 'getStatus' | ConvertTo-Json -Compress -Depth 6)"
if (Get-Process sing-box -ErrorAction SilentlyContinue) {
    $site = 'zzyqkeniw.com'
    Say "blocked site: $((Resolve-DnsName $site -ErrorAction SilentlyContinue | Out-String).Trim()) $($Error[0])"
    Say "allowed site: $((Resolve-DnsName github.com -Type A -ErrorAction SilentlyContinue).IPAddress)"
    curl.exe -s -o NUL -m 15 -w "SMOKE github.com while On: %{http_code} %{remote_ip}`n" https://github.com/
    $null = Ask 'setCustomBlockList' @{ source = $web; text = 'one.example.com' }; Age
    $r = Ask 'setBlockListDaily' @{ enabled = $true }
    Check 'own web list while Wayfork is On' (-not $r.error -and $r.status.entries -gt 50000) ($r | ConvertTo-Json -Compress)
}
# Closing hides the window to the tray; the daily update goes on from there.
Add-Type 'using System; using System.Runtime.InteropServices; public class Win { [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string c, string t); [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h); [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l); }'
$null = Ask 'updateBlockList'
function StartApp {
    $script:app = Start-Process "$install\wayfork.exe" -PassThru
    Start-Sleep 12
}
Stop-Process -Name wayfork -Force -ErrorAction SilentlyContinue; Start-Sleep 2
StartApp
$window = [Win]::FindWindow([NullString]::Value, 'Wayfork'); $before = [Win]::IsWindowVisible($window)
$null = [Win]::PostMessage($window, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero); Start-Sleep 3
$after = [Win]::IsWindowVisible($window)
Age '202001010000'
$ok = WaitFor { (Sidecar).version -gt '202612010000' } 90
Check 'app in the tray: updated in the background' ($ok -and $before -and -not $after -and -not $app.HasExited) "window $window visible $before, then $after, app alive $(-not $app.HasExited), $((Sidecar).version)"
Stop-Process -Name wayfork -Force; Start-Sleep 2
StartApp
Age; Stop-Process -Name wayfork -Force; Start-Sleep 90
Check 'app gone: no update any more' (Aged) "$((Sidecar).checkedAt), sing-box runs: $([bool](Get-Process sing-box -ErrorAction SilentlyContinue))"
Say "service log since the app start:"
Get-Content 'C:\ProgramData\Wayfork\logs\daemon.log' | Select-Object -Skip $n | Select-Object -First 70 | ForEach-Object { Say "  $_" }
$null = Ask 'stop'
$guard | Stop-Process -Force -ErrorAction SilentlyContinue
Get-Content "$env:LOCALAPPDATA\Wayfork\logs\*.log" -ErrorAction SilentlyContinue | Select-String 'block list|error|daily' | Select-Object -Last 15 | ForEach-Object { Say "  app: $_" }

Say '--- 11 service log and removal'
Get-ChildItem 'C:\ProgramData\Wayfork\logs' | ForEach-Object { Say $_.Name }
Get-Content 'C:\ProgramData\Wayfork\logs\daemon.log' -ErrorAction SilentlyContinue | Select-String 'block list' | ForEach-Object { Say "  $_" }
$code = Installer $New '/uninstall /quiet /norestart'
Check 'uninstall removes the list' ($code -eq 0 -and -not (Test-Path "$run\block-ads.srs") -and -not (Test-Path "$run\block-ads.daily")) "exit $code"
Say "DONE, $script:bad failed"
