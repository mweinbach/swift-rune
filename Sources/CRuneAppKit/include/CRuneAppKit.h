#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Seconds since any session input, including events delivered to other apps.
double rune_mac_system_idle_seconds(void);

/// Process launch probes. Role and session reads may run before NSApplication exists.
int32_t rune_app_has_graphic_access(void);
int32_t rune_app_current_task_role(void);
int32_t rune_app_set_task_role(int32_t role);
uint32_t rune_app_current_thread_qos(int32_t *relative_priority);
int32_t rune_app_set_thread_qos(uint32_t qos, int32_t relative_priority);
/// Returns zero only if the caller should poll for the remaining timeout.
int32_t rune_app_wait_relaunch_parent(uint32_t pid, uint32_t timeout_ms);
int32_t rune_app_has_window_server_session(void);
void rune_app_warm_symbol_images(void);

/// The worker-side minimized query cannot enter AppKit or wait for the UI.
/// Use a single published byte on macOS 14, before Swift's Atomic is available.
static inline uint8_t rune_minimized_cache_load(const uint8_t *storage) {
    return __atomic_load_n(storage, __ATOMIC_ACQUIRE);
}
static inline void rune_minimized_cache_store(uint8_t *storage, uint8_t state) {
    __atomic_store_n(storage, state, __ATOMIC_RELEASE);
}

/// Application accessibility attributes use 0 for manual, 1 for enhanced.
typedef int32_t (*RuneAXRead)(int32_t attribute);
typedef void (*RuneAXSet)(int32_t attribute, int32_t enabled, int32_t workspace_active);

/// Call on the main thread, once an application exists. The callbacks live
/// for the process lifetime. No window or application instance is retained.
void rune_app_ax_install(void *application, RuneAXRead read, RuneAXSet write);
int32_t rune_app_ax_workspace_active(void);

#ifdef __cplusplus
}
#endif
