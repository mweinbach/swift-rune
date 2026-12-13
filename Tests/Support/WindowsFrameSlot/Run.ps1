$ErrorActionPreference = 'Stop'
$Root = Resolve-Path (Join-Path $PSScriptRoot '../../..')
$Temp = Join-Path ([System.IO.Path]::GetTempPath()) ("rune-frame-slot-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $Temp | Out-Null
try {
    $Binary = Join-Path $Temp 'FrameSlot.exe'
    & clang++ -std=c++17 -Wall -Wextra -D_WIN32_WINNT=0x0A00 -I (Join-Path $Root 'Sources/CRuneWin32') (Join-Path $PSScriptRoot 'FrameSlot.cpp') -o $Binary -luser32
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    & $Binary
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally {
    Remove-Item -LiteralPath $Temp -Recurse -Force
}
