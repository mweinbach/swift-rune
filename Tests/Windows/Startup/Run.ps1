# Run in a Windows Swift/Visual Studio developer PowerShell.
$ErrorActionPreference = 'Stop'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('RuneStartup-' + [Guid]::NewGuid())
[void][IO.Directory]::CreateDirectory($scratch)
Push-Location $scratch
try {
    $bridge = Join-Path $PSScriptRoot '../../../Sources/CRuneWin32'
    . "$PSScriptRoot/../HostBridge.ps1"
    Build-RuneWindowProbe -Bridge $bridge -Source "$PSScriptRoot/flash.c" -Output 'FlashProbe.exe' -IncludesHost
    & ./FlashProbe.exe
    if ($LASTEXITCODE -ne 0) { throw "Taskbar probe failed with $LASTEXITCODE" }
    & clang-cl /nologo /O2 /std:c11 "/I$bridge/include" "$PSScriptRoot/menu_theme.c" "$bridge/MenuTheme.c" /Fe:MenuThemeProbe.exe
    if ($LASTEXITCODE -ne 0) { throw "Menu theme probe compilation failed with $LASTEXITCODE" }
    & ./MenuThemeProbe.exe
    if ($LASTEXITCODE -ne 0) { throw "Menu theme probe failed with $LASTEXITCODE" }
    & swift run --package-path $PSScriptRoot StartupProbe
    if ($LASTEXITCODE -ne 0) { throw "First-paint probe failed with $LASTEXITCODE" }
} finally {
    Pop-Location
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
