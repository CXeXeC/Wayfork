# Temporary: switches between our build and the developer's and checks the service each time.
param([string]$New, [string]$Old, [string]$Call, [string]$Root)
$ErrorActionPreference = 'Continue'
$install = 'C:\Program Files\Wayfork'
$client = "$install\pipecall.exe"
$script:bad = 0
function Say($text) { Write-Host "SWITCH $text" }
function Check($name, $ok, $detail) {
    if (-not $ok) { $script:bad++ }
    Say "$(if ($ok) { 'ok  ' } else { 'FAIL' }) $name  [$detail]"
}
function WaitFor([scriptblock]$what, $seconds) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) { if (& $what) { return $true }; Start-Sleep -Milliseconds 500 }
    return $false
}
function ServiceState {
    $s = Get-CimInstance Win32_Service -Filter "Name='Wayfork'"
    $key = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\Wayfork' -ErrorAction SilentlyContinue
    if (-not $s) { return "no service, registry key $([bool]$key)" }
    return "$($s.State), start $($s.StartMode), marked for deletion $([bool]$key.DeleteFlag)"
}
function Run($path, $arguments) {
    $log = "$env:TEMP\setup-$([guid]::NewGuid()).log"
    $p = Start-Process $path -ArgumentList "$arguments /quiet /norestart /log $log" -PassThru -Wait
    Say "  installer exit $($p.ExitCode)"
    return $p.ExitCode
}
# The service answers the pipe, and the real app gets it to start the engine.
function Probe($step, $version, [switch]$leaveRunning) {
    $state = ServiceState
    Check "$step service" ($state -like 'Running, start Auto*') $state
    Copy-Item $Call $client -Force
    $info = & $client getInfo
    Check "$step pipe answers" ($info -match [regex]::Escape("`"$version`"")) $info
    $app = Start-Process "$install\wayfork.exe" -PassThru
    $on = WaitFor { Get-Process sing-box -ErrorAction SilentlyContinue } 60
    Check "$step app reaches the service" $on "engine started $on, app alive $(-not $app.HasExited)"
    Remove-Item $client -Force
    if ($leaveRunning) { Say "  app left running"; return }
    Copy-Item $Call $client -Force; $null = & $client stop; Remove-Item $client -Force
    Stop-Process -Name wayfork -Force -ErrorAction SilentlyContinue
    Start-Sleep 5
}
function Removed($step) {
    $gone = WaitFor { -not (Get-Service Wayfork -ErrorAction SilentlyContinue) } 30
    Check "$step service gone" $gone (ServiceState)
    Say "  left over: processes [$((Get-Process wayfork, wayfork-service, sing-box -ErrorAction SilentlyContinue).Name -join ',')], files [$((Get-ChildItem $install -ErrorAction SilentlyContinue).Name -join ',')]"
}

$store = (Get-Content "$Root\fixtures\singbox\block-list\input.json" -Raw | ConvertFrom-Json).store
$store.tunnels = @(); $store.PSObject.Properties.Remove('defaultTunnelID')
$store.lists = @($store.lists | Where-Object { $_.target -eq 'direct' })
$store.rules = @($store.rules | Where-Object { $_.listID -eq $store.lists[0].id })
$store.settings.connectOnLaunch = $true
New-Item -ItemType Directory -Force "$env:LOCALAPPDATA\Wayfork" | Out-Null
[IO.File]::WriteAllText("$env:LOCALAPPDATA\Wayfork\store.json", ($store | ConvertTo-Json -Depth 12))
# Whatever happens to the network of this machine, it comes back.
$guard = Start-Process powershell -ArgumentList '-Command "Start-Sleep 900; Stop-Service Wayfork -Force; Stop-Process -Name sing-box,wayfork -Force"' -PassThru

Say '--- 1 install ours'
$null = Run $New '/install'; Probe '1' '0.15.4'
Say '--- 2 uninstall ours'
$null = Run $New '/uninstall'; Removed '2'
Say '--- 3 install the original'
$null = Run $Old '/install'; Probe '3' '0.15.0'
Say '--- 4 ours over the original'
$null = Run $New '/install'; Probe '4' '0.15.4'
Say '--- 5 original over ours, without uninstalling (a downgrade)'
$null = Run $Old '/install'; $state = ServiceState
Check '5 service still there' ($state -like 'Running*') $state
Say "  version now: $((Get-Item "$install\wayfork-service.exe").VersionInfo.FileVersion)"
Copy-Item $Call $client -Force; Say "  pipe: $(& $client getInfo)"; Remove-Item $client -Force
Say '--- 6 uninstall ours while the app is running and On'
Probe '6' '0.15.4' -leaveRunning
$null = Run $New '/uninstall'; Removed '6'
Say '--- 7 install the original, the old app process maybe still there'
$null = Run $Old '/install'; Stop-Process -Name wayfork -Force -ErrorAction SilentlyContinue; Probe '7' '0.15.0' -leaveRunning
Say '--- 8 uninstall the original while running, then ours'
$null = Run $Old '/uninstall'; Removed '8'
$null = Run $New '/install'; Stop-Process -Name wayfork -Force -ErrorAction SilentlyContinue; Probe '8' '0.15.4'
Say '--- 9 ours once more on top of itself'
$null = Run $New '/install'; Probe '9' '0.15.4'
Say '--- 10 clean up'
Get-Content 'C:\ProgramData\Wayfork\logs\daemon.log' -ErrorAction SilentlyContinue | Select-String 'error|fail|refus' | Select-Object -Last 20 | ForEach-Object { Say "  $_" }
$null = Run $New '/uninstall'; Removed '10'
Say "DONE, $script:bad failed"
