#pragma once
#include "include/CRuneLinux.h"
#include "../CSDL2/shim.h"
#include "../CRuneGL/include/RuneGLEmbed.h"

// The display connection and native window identity stay immutable until
// close. An outstanding worker borrows them while the main thread paints.
typedef struct RuneLinuxCPUFrames {
    int32_t kind;
    void *display;
    uintptr_t native;
    int32_t screen;
    bool explicit_sync;
    bool has_alpha;
    bool retired;
    void *buffers;
    RuneLinuxGPUPreparation *gpu;
} RuneLinuxCPUFrames;

SDL_Window *rune_cpu_create_window(const char *title, int width, int height, Uint32 flags);
RuneLinuxCPUFrames *rune_cpu_frames_create(SDL_Window *window);
void rune_cpu_frames_destroy(RuneLinuxCPUFrames *frames);
void rune_cpu_frames_trim(RuneLinuxCPUFrames *frames);
int32_t rune_cpu_frames_present(RuneLinuxCPUFrames *frames, const uint8_t *pixels, int32_t width, int32_t height,
                                int32_t stride, const uint32_t *rects, uint32_t count, bool opaque);

RuneLinuxCPUFrames *rune_linux_cpu_frames(RuneLinuxWindow *host);
bool rune_cpu_gpu_current(void);
bool rune_cpu_gpu_begin(RuneLinuxCPUFrames *frames, int width, int height);
bool rune_cpu_gpu_swap(RuneLinuxCPUFrames *frames);
bool rune_cpu_gpu_interval(RuneLinuxCPUFrames *frames, bool enabled);
void rune_cpu_gpu_end(void);
