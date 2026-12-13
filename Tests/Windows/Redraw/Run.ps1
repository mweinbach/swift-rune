# Run from a Visual Studio developer PowerShell with clang-cl and the Windows SDK.
$ErrorActionPreference = 'Stop'
$bridge = Join-Path $PSScriptRoot '../../../Sources/CRuneWin32'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('RuneRedraw-' + [guid]::NewGuid())
[void][IO.Directory]::CreateDirectory($scratch)
Push-Location $scratch
try {
    . "$PSScriptRoot/../HostBridge.ps1"
    Build-RuneWindowProbe -Bridge $bridge -Source "$PSScriptRoot/probe.c" -Output 'Probe.exe'
    & ./Probe.exe
    if ($LASTEXITCODE -ne 0) { throw "Redraw probe failed with exit code $LASTEXITCODE" }
} finally {
    Pop-Location
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
