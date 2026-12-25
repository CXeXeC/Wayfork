param([string]$Arch = 'both')
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
& "$PSScriptRoot\release-real.ps1" -Arch both
if ($LASTEXITCODE) { exit 1 }
# The version before, to install over.
git -C $root fetch origin feat/blocklist-updates --depth 20
$old = Join-Path (Split-Path $root) 'old'
git -C $root worktree add --detach $old 5404014
Push-Location "$old\windows\app"; flutter pub get | Out-Null; Pop-Location
& "$old\scripts\release-windows.ps1" -Arch both
if ($LASTEXITCODE) { exit 1 }
Push-Location "$root\windows\service"; go build -o "$root\pipecall.exe" ./cmd/pipecall; Pop-Location
& "$PSScriptRoot\smoke.ps1" -New (Get-Item "$root\build\release-windows\*.exe").FullName -Old (Get-Item "$old\build\release-windows\*.exe").FullName -Call "$root\pipecall.exe" -Root $root
exit 0
