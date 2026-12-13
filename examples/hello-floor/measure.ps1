<#
Measure private working set (Task Manager Memory) and private bytes on Windows.
Run in an x64 developer shell with Swift, clang++ and the Windows SDK.

  pwsh examples/hello-floor/measure.ps1
  pwsh examples/hello-floor/measure.ps1 -Adapter nvidia -Settle 12
  pwsh examples/hello-floor/measure.ps1 -NoBuild -Bin path\to\release

The bare stages use an independently linked build of the same sample to keep
SwiftPM startup objects and the Swift runtime out of the baseline.
#>
param(
    [string]$Adapter = '',
    [ValidateRange(0, 3600)][int]$Settle = 8,
    [switch]$NoBuild,
    [string]$Bin = ''
)
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'Private working set counters require Windows.' }
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not $Bin) {
    $Bin = swift build --package-path $repo -c release --show-bin-path
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
}
if (-not $NoBuild) {
    swift build --package-path $repo -c release --product rune-hello-floor
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
    $bare = Join-Path $repo 'Sources\CRuneHelloFloorBare'
    $main = Join-Path $repo 'Sources\Examples\RuneHelloFloorBare\main.c'
    $native = Join-Path $Bin 'rune-hello-floor-bare.native.exe'
    $flags = @(
        '-O2', '-std=c++17', '-D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH',
        "-I$bare\include", '-x', 'c++', "$bare\Bare.cpp", $main,
        '-Wl,/SUBSYSTEM:WINDOWS,/ENTRY:mainCRTStartup', '-luser32', '-lgdi32', '-ldwmapi', '-o', $native
    )
    & clang++.exe @flags
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
}

$rows = @(
    @{ Step = 'Bare window with GDI'; Args = 'win32' }
    @{ Step = 'D3D12 device'; Args = 'd3d12 device' }
    @{ Step = 'D3D12 with command queue'; Args = 'd3d12 queue' }
    @{ Step = 'D3D12 with swap chain'; Args = 'd3d12 swapchain' }
    @{ Step = 'D3D12 with one frame'; Args = 'd3d12 frame' }
    @{ Step = 'D3D11 device'; Args = 'd3d11 device' }
    @{ Step = 'D3D11 with swap chain'; Args = 'd3d11 swapchain' }
    @{ Step = 'D3D11 with one frame'; Args = 'd3d11 frame' }
    @{ Step = 'Rune empty window'; Env = @{ HELLO_FLOOR_STEP = 'empty' } }
    @{ Step = 'Rune text'; Env = @{ HELLO_FLOOR_STEP = 'text' } }
    @{ Step = 'Rune backdrop blur'; Env = @{ HELLO_FLOOR_STEP = 'effect' } }
    @{ Step = 'Rune text with 4 to 64 MiB GPU blocks'; Env = @{ HELLO_FLOOR_STEP = 'text'; HELLO_FLOOR_MEMORY_POLICY = 'manual:4-64' } }
    @{ Step = 'Rune text without effect warmup'; Env = @{ HELLO_FLOOR_STEP = 'text'; HELLO_FLOOR_WARM = 'none' } }
    @{ Step = 'Rune text on CPU'; Env = @{ HELLO_FLOOR_STEP = 'text'; RUNE_CPU_FIRST = 'only' } }
)

$table = foreach ($row in $rows) {
    $product = if ($row.Args) { 'rune-hello-floor-bare.native.exe' } else { 'rune-hello-floor.exe' }
    $exe = Join-Path $Bin $product
    if (-not (Test-Path -LiteralPath $exe)) { throw "Missing executable $exe" }
    $start = [Diagnostics.ProcessStartInfo]::new($exe)
    $start.UseShellExecute = $false
    if ($row.Args) { $start.Arguments = $row.Args }
    foreach ($name in 'HELLO_FLOOR_STEP', 'HELLO_FLOOR_MEMORY_POLICY', 'HELLO_FLOOR_WARM', 'RUNE_CPU_FIRST',
                      'WGPU_ADAPTER_NAME', 'HELLO_FLOOR_ADAPTER') {
        $start.Environment.Remove($name) | Out-Null
    }
    if ($row.Env) {
        foreach ($pair in $row.Env.GetEnumerator()) { $start.Environment[$pair.Key] = $pair.Value }
    }
    if ($Adapter) {
        $start.Environment['WGPU_ADAPTER_NAME'] = $Adapter
        $start.Environment['HELLO_FLOOR_ADAPTER'] = $Adapter
    }
    $process = [Diagnostics.Process]::Start($start)
    try {
        Start-Sleep -Seconds $Settle
        if ($process.HasExited) { throw "$($row.Step) exited early ($($process.ExitCode))" }
        if ($row.Args -and ($process.Modules.ModuleName -contains 'swiftCore.dll')) {
            throw 'Bare sample loaded the Swift runtime. Rebuild with this script before measuring.'
        }
        $counters = Get-CimInstance Win32_PerfRawData_PerfProc_Process -Filter "IDProcess = $($process.Id)"
        if ($null -eq $counters.WorkingSetPrivate -or $null -eq $counters.PrivateBytes) {
            throw "No memory counters for $($row.Step)"
        }
        $line = [pscustomobject]@{
            Step = $row.Step
            'Private working set MiB' = [math]::Round($counters.WorkingSetPrivate / 1MB, 1)
            'Private bytes MiB' = [math]::Round($counters.PrivateBytes / 1MB, 1)
        }
        Write-Host ('{0,-40} {1,6:N1} MiB' -f $line.Step, $line.'Private working set MiB')
        $line
    } finally {
        if (-not $process.HasExited) {
            $process.CloseMainWindow() | Out-Null
            if (-not $process.WaitForExit(3000)) { $process.Kill() }
        }
        $process.Dispose()
    }
}
"Adapter $(if ($Adapter) { $Adapter } else { 'default' }), measured after $Settle s"
$table | Format-Table -AutoSize
