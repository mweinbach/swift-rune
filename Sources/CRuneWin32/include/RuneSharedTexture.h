#ifndef RUNE_SHARED_TEXTURE_H
#define RUNE_SHARED_TEXTURE_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneWinSharedFrame RuneWinSharedFrame;
typedef struct RuneWinSharedHandle RuneWinSharedHandle;
typedef struct RuneWinD3D11Bridge RuneWinD3D11Bridge;

typedef struct RuneWinTextureDesc {
    uint32_t width, height, array_size, mip_levels, sample_count;
    int32_t dxgi_format;
} RuneWinTextureDesc;

typedef struct RuneWinTextureRequest {
    const uint16_t *name;
    RuneWinSharedHandle *handle;
    uint32_t width, height, array_slice;
    int32_t dxgi_format;
    const uint16_t *acquire_name;
    RuneWinSharedHandle *acquire_handle;
    uint64_t acquire_value;
    const uint16_t *release_name;
    uint64_t release_value;
} RuneWinTextureRequest;

/* A successful take consumes the NT handle. Borrowed handles are duplicated.
 * Managed handles retain opened D3D resources across repeated bridge imports. */
RuneWinSharedHandle *rune_win_handle_open(void *raw, int take, char *error, size_t capacity);
RuneWinSharedHandle *rune_win_handle_named(const uint16_t *name);
void rune_win_handle_drop(RuneWinSharedHandle *handle);
uint64_t rune_win_shared_idle_bytes(uint32_t *plane_count);
void rune_win_shared_trim(void);
void rune_win_shared_trim_owner(uint64_t owner, int keep_one);
void rune_win_shared_release_removed_device(void);
int rune_win_handle_poll_fence(const uint16_t *name, RuneWinSharedHandle *handle, uint64_t value,
                               char *error, size_t capacity);
int rune_win_describe_texture(void *texture, int d3d12, RuneWinTextureDesc *desc, char *error, size_t capacity);
RuneWinSharedHandle *rune_win_share_texture(void *texture, int d3d12, char *error, size_t capacity);
RuneWinD3D11Bridge *rune_win_bridge_create(void *device, char *error, size_t capacity);
void rune_win_bridge_destroy(RuneWinD3D11Bridge *bridge);
uint32_t rune_win_bridge_count(const RuneWinD3D11Bridge *bridge);
void rune_win_bridge_clear(RuneWinD3D11Bridge *bridge);
RuneWinSharedHandle *rune_win_bridge_import(RuneWinD3D11Bridge *bridge, void *context, void *texture,
                                            uint32_t slice, uint32_t x, uint32_t y, uint32_t width, uint32_t height,
                                            RuneWinSharedHandle **fence, uint64_t *value, char *error, size_t capacity);

RuneWinSharedFrame *rune_win_shared_capture_owned(const RuneWinTextureRequest *request, uint64_t owner, int gpu_copy,
                                                 char *error, size_t capacity);
RuneWinSharedFrame *rune_win_shared_capture_ex(const RuneWinTextureRequest *request, int gpu_copy,
                                               char *error, size_t capacity);
typedef void (*RuneWinSharedRelease)(void *owner);
/* Retire producer leases after GPU read completion. */
void rune_win_shared_when_ready(RuneWinSharedFrame *frame, void *owner, RuneWinSharedRelease release);
int rune_win_shared_read_planes(RuneWinSharedFrame *frame, uint8_t *first, size_t first_size,
                                uint8_t *second, size_t second_size, char *error, size_t capacity);
// Remember the current window's adapter. D3D devices are created on demand.
void rune_win_shared_note_window(void);
int rune_win_shared_adapter(int32_t *high, uint32_t *low);
RuneWinSharedFrame *rune_win_shared_capture(const uint16_t *name, uint32_t width, uint32_t height,
                                            const uint16_t *fence, uint64_t value, int gpu_copy,
                                            char *error, size_t capacity);
void rune_win_shared_destroy(RuneWinSharedFrame *frame);
/* Borrow the owned D3D11 copy only while the frame is live. */
void *rune_win_shared_texture(RuneWinSharedFrame *frame);
int rune_win_shared_read(RuneWinSharedFrame *frame, uint8_t *destination, size_t count, char *error, size_t capacity);
int rune_win_shared_gl_available(void);
// Copies to an allocated RGBA8 texture on the current WGL context without reading pixels to the CPU.
int rune_win_shared_copy_gl(void *frame, uint32_t texture);
// Uploads D3D mapped BGRA rows straight to GL on drivers without hardware interop.
int rune_win_shared_upload_gl(void *frame, uint32_t texture);

#ifdef __cplusplus
}
#endif
#endif
