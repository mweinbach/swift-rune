#pragma once
#ifdef _WIN32
#include <windows.h>
#include <stdint.h>
#include "include/RuneWinPresentation.h"
#include "include/CRuneWin32.h"
#include "include/RuneWinVideoLayer.h"
#ifdef __cplusplus
extern "C" {
#endif
typedef struct RuneDXGIPresenter RuneDXGIPresenter;
RuneDXGIPresenter *rune_dxgi_open(HWND window, UINT wake);
RuneDXGIPresenter *rune_dxgi_open_warp_handover(HWND window, UINT wake);
// The ordinary CPU-first window keeps its GDI content visible until the first
// completed DXGI frame commits through an independent DirectComposition target.
RuneDXGIPresenter *rune_dxgi_open_visual(HWND window, UINT wake, int cpu_first, int transparent, int topmost);
RuneWinVideoTree rune_dxgi_video_tree(const RuneDXGIPresenter *presenter);
int rune_dxgi_video_vrr_guard(const RuneDXGIPresenter *presenter);
int rune_dxgi_hardware_visual(const RuneDXGIPresenter *presenter);
HRESULT rune_dxgi_set_topmost(RuneDXGIPresenter *presenter, int enabled);
const char *rune_dxgi_whole_frames_reason(const RuneDXGIPresenter *presenter);
int rune_dxgi_resize_sync(RuneDXGIPresenter *presenter, RuneWinResizeCommand command);
void rune_dxgi_close(RuneDXGIPresenter *presenter, int current);
// 1 has a frame target, 0 is waiting for room, -1 returns the host to WGL.
int rune_dxgi_prepare(RuneDXGIPresenter *presenter, int32_t *configuration);
int rune_dxgi_valid(const RuneDXGIPresenter *presenter);
int rune_dxgi_uses_visual(const RuneDXGIPresenter *presenter);
int rune_dxgi_is_warp(const RuneDXGIPresenter *presenter);
// Arms the frame-latency wait for the next motion frame; returns 1 if already ready, 0 if wait is armed.
int rune_dxgi_arm_next(RuneDXGIPresenter *presenter);
// Handles the frame-latency wait's wake (b2b3ced72): 0 is a stale wake (ignore), 1 signalled,
// 2 timed out (the frame stays owed; redraw to re-check liveness and re-arm), 3 a backed-off
// probe draw, 4 a failed wait. Any nonzero result asks for a redraw.
int rune_dxgi_ready(RuneDXGIPresenter *presenter, ULONG_PTR token);
int rune_dxgi_present(RuneDXGIPresenter *presenter, int width, int height, const int32_t *rects, int count, int vsync);
int rune_dxgi_copy_buffers(RuneDXGIPresenter *presenter, int width, int height);
int rune_dxgi_present_copy(RuneDXGIPresenter *presenter, int width, int height, const int32_t *rects, int count,
                           int vsync, const int32_t *copies, int copy_count);
int rune_dxgi_present_count(RuneDXGIPresenter *presenter, uint32_t *count);
int rune_dxgi_stats(RuneDXGIPresenter *presenter, RuneWinFrameStatistics *out);
void rune_dxgi_report(const char *path, const char *detail, HRESULT result);
#ifdef __cplusplus
}
#endif
#endif
