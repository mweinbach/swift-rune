$ErrorActionPreference = 'Stop'
$Root = Resolve-Path (Join-Path $PSScriptRoot '../../..')
$Native = Join-Path $Root 'Sources/CRuneWin32'
$Temp = Join-Path ([System.IO.Path]::GetTempPath()) ("rune-instance-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $Temp | Out-Null
try {
    $Binary = Join-Path $Temp 'Probe.exe'
    & clang++ -std=c++17 -Wall -Wextra -D_WIN32_WINNT=0x0A00 -I (Join-Path $Native 'include') (Join-Path $Native 'SingleInstance.cpp') (Join-Path $Native 'WindowsRelaunch.cpp') (Join-Path $PSScriptRoot 'Probe.cpp') -o $Binary -luser32 -lshell32 -ladvapi32
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    & $Binary
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally {
    Remove-Item -LiteralPath $Temp -Recurse -Force
}
