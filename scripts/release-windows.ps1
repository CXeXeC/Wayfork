param([string]$Arch = 'both')
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
& "$PSScriptRoot\release-real.ps1" -Arch both
if ($LASTEXITCODE) { exit 1 }
# The developer's published 0.15.0, the same file a user downloads.
$old = "$env:TEMP\Wayfork-0.15.0.exe"
Invoke-WebRequest 'https://github.com/fosteev/Wayfork/releases/download/v0.15.0/Wayfork-0.15.0.exe' -OutFile $old
Push-Location "$root\windows\service"; go build -o "$root\pipecall.exe" ./cmd/pipecall; Pop-Location
& "$PSScriptRoot\switch.ps1" -New (Get-Item "$root\build\release-windows\*.exe").FullName -Old $old -Call "$root\pipecall.exe" -Root $root
exit 0
