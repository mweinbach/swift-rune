#pragma once
#include <stdbool.h>
#include <stdint.h>

// Non-blocking xdg_activation_v1. The application owns the deadline and
// SDL or GDK owns reads from the shared display. Use only on the window thread.
typedef struct RuneLinuxFlash RuneLinuxFlash;

enum {
    RuneFlashFailed = -1, RuneFlashWaiting = 0, RuneFlashBound,
    RuneFlashUnsupported, RuneFlashToken, RuneFlashSynced
};

// A minimized window can still request attention. A hidden window cannot.
bool rune_linux_flash_shown(uint32_t id);
RuneLinuxFlash *rune_linux_flash_create(uint32_t id);
// Source-owned activation (e.g. layer-shell). Surface and seat must belong
// to this display. Pass a NULL seat to omit the input serial.
RuneLinuxFlash *rune_linux_activation_create(void *display, void *surface);
bool rune_linux_activation_bind(RuneLinuxFlash *flash, void *registry, uint32_t name);
bool rune_linux_activation_request(RuneLinuxFlash *flash, uint32_t serial, void *seat, const char *app_id);
// Window activations send set_surface before set_app_id. Their caller
// owns timeouts and consumes the token without a flash completion fence.
bool rune_linux_window_token(RuneLinuxFlash *flash, uint32_t serial, void *seat, const char *app_id);
bool rune_linux_window_activate(RuneLinuxFlash *flash, const char *token);
bool rune_linux_flash_discover(RuneLinuxFlash *flash);
bool rune_linux_flash_request(RuneLinuxFlash *flash);
bool rune_linux_flash_activate(RuneLinuxFlash *flash, const char *token);
// A token, if present, is borrowed until cancel or destroy.
int rune_linux_flash_poll(RuneLinuxFlash *flash, const char **token);
void rune_linux_flash_cancel(RuneLinuxFlash *flash);
void rune_linux_flash_destroy(RuneLinuxFlash *flash);
