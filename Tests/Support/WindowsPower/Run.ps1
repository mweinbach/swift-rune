$ErrorActionPreference = 'Stop'
$Root = Resolve-Path (Join-Path $PSScriptRoot '../../..')
$Native = Join-Path $Root 'Sources/CRuneWin32'
$Temp = Join-Path ([System.IO.Path]::GetTempPath()) ("rune-power-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $Temp | Out-Null
try {
    $Binary = Join-Path $Temp 'Probe.exe'
    & clang -std=c11 -Wall -Wextra -D_WIN32_WINNT=0x0A00 -I (Join-Path $Native 'include') (Join-Path $Native 'WindowsPower.c') (Join-Path $Native 'WindowLifecycle.c') (Join-Path $PSScriptRoot 'Probe.c') -o $Binary -luser32 -ldwmapi
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    & $Binary
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally {
    Remove-Item -LiteralPath $Temp -Recurse -Force
}
