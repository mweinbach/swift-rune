# Shared production window host for standalone native probes. Call from
# a fresh temporary build directory in a VS Developer PowerShell.
function Build-RuneWindowProbe {
    param(
        [Parameter(Mandatory)] [string] $Bridge,
        [Parameter(Mandatory)] [string] $Source,
        [Parameter(Mandatory)] [string] $Output,
        [switch] $IncludesHost
    )
    $cppFiles = @(
        'AdapterPolicy.cpp', 'PresentDXGI.cpp', 'PresentInterop.cpp', 'PresentQueue.cpp',
        'PresentResize.cpp', 'SharedTexture.cpp', 'Touchpad.cpp', 'UISettings.cpp', 'WGLHandover.cpp'
    )
    $cFiles = @(
        'CpuDib.c', 'CustomFrame.c', 'GroupWake.c', 'LazyGL.c', 'Occlusion.c', 'OverlayPointer.c',
        'Taskbar.c', 'WGLWorker.c', 'WindowIme.c', 'WindowLifecycle.c', 'WindowShow.c'
    )
    # The notification-state probe includes Win32.c to override the shell
    # queries without changing the user's actual notification preferences.
    if (-not $IncludesHost) { $cFiles += 'Win32.c' }
    $cppSources = $cppFiles | ForEach-Object { Join-Path $Bridge $_ }
    $hostSources = $cFiles | ForEach-Object { Join-Path $Bridge $_ }
    $includes = @("/I$Bridge/include", "/I$Bridge")
    & clang-cl.exe /nologo /c /O2 /Gy /EHsc /std:c++17 /DNOMINMAX @includes @cppSources
    if ($LASTEXITCODE -ne 0) { throw "Windows native bridge compilation failed with $LASTEXITCODE" }
    $objects = $cppFiles | ForEach-Object { [IO.Path]::ChangeExtension($_, '.obj') }
    $libraries = @(
        'user32.lib', 'gdi32.lib', 'dwmapi.lib', 'comctl32.lib', 'imm32.lib', 'opengl32.lib',
        'dcomp.lib', 'shell32.lib', 'd3d11.lib', 'd3d12.lib', 'dxgi.lib', 'dxguid.lib', 'ole32.lib',
        'uuid.lib', 'runtimeobject.lib', 'advapi32.lib', 'oleaut32.lib'
    )
    & clang-cl.exe /nologo /O2 /Gy /std:c11 @includes @hostSources $Source @objects "/Fe:$Output" /link /OPT:REF @libraries
    if ($LASTEXITCODE -ne 0) { throw "Building $Output failed with $LASTEXITCODE" }
}
