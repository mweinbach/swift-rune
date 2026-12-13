#ifndef RUNE_DESKTOP_HOTKEYS_H
#define RUNE_DESKTOP_HOTKEYS_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

/* A manager owns its native registrations and finishes callbacks before close returns.
   Key names use ParsedShortcut's canonical lowercase US physical-key names.
   Modifier bits: Ctrl=1, Alt=2, Shift=4, Super=8. The optional activation token is
   borrowed for the call. The public ID range is independent of OS limits. */
typedef void (*RuneHotkeySink)(void *context, uint32_t id, const char *activation_token);
enum {
    RUNE_HOTKEY_OK = 0,
    RUNE_HOTKEY_CONFLICT = 1,
    RUNE_HOTKEY_INVALID = 2,
    RUNE_HOTKEY_UNKNOWN_ID = 3,
    RUNE_HOTKEY_UNSUPPORTED = 4,
    RUNE_HOTKEY_DENIED = 5,
    RUNE_HOTKEY_FAILED = 6
};

/* Hold-to-talk phases (upstream b95c7652a). A manager opened with `open_phased` reports
   every press through the phase sink and, for bindings registered with `wants_release`,
   one RELEASED once the chord's key goes up. A manager opened with the legacy `open`
   only ever receives presses. */
enum {
    RUNE_HOTKEY_PRESSED = 0,
    RUNE_HOTKEY_RELEASED = 1
};
typedef void (*RuneHotkeyPhaseSink)(void *context, uint32_t id, uint8_t phase, const char *activation_token);
/* Raw key transitions used for modifier double-press detection. Every non-repeat key
   transition is reported so non-modifier presses can cancel a pending tap; `key` is the
   Win32 virtual key, or on X11 a keysym (the key's physical modifier keysym
   Shift_L 0xffe1 .. Super_R 0xffec at any level, else its level-0 keysym), and `time_ms` the native
   event time in milliseconds (wraps at 2^32). Called on the manager's listener thread. */
typedef void (*RuneHotkeyModifierSink)(void *context, uint32_t key, uint8_t down, uint32_t time_ms);

/* `register_ex` with wants_release == 0 is equivalent to `register`. `set_modifier_sink`
   with a NULL sink disables raw key observation; it returns RUNE_HOTKEY_UNSUPPORTED where
   the backend cannot observe raw modifier keys. */
#define RUNE_HOTKEY_API(prefix) \
    void *rune_##prefix##_hotkeys_open(RuneHotkeySink sink, void *context, int *status); \
    void *rune_##prefix##_hotkeys_open_phased(RuneHotkeyPhaseSink sink, void *context, int *status); \
    int rune_##prefix##_hotkeys_register(void *manager, uint32_t id, uint8_t mods, const char *name); \
    int rune_##prefix##_hotkeys_register_ex(void *manager, uint32_t id, uint8_t mods, const char *name, \
                                            uint8_t wants_release); \
    int rune_##prefix##_hotkeys_set_modifier_sink(void *manager, RuneHotkeyModifierSink sink, void *context); \
    int rune_##prefix##_hotkeys_unregister(void *manager, uint32_t id); \
    void rune_##prefix##_hotkeys_close(void *manager)

#if defined(_WIN32)
RUNE_HOTKEY_API(win);
#elif defined(__linux__) && !defined(__ANDROID__)
int rune_hotkeys_uses_wayland(void);
RUNE_HOTKEY_API(x11);
RUNE_HOTKEY_API(portal);

/* The app-level portal host binds the full accepted set in one session. The
   caller owns all members until bind returns. A non-null output session must
   be released with rune_portal_hotkeys_free. A null key reports Session.Closed. */
typedef struct {
    const char *key;
    const char *description;
    const char *preferred_trigger;
    uint8_t bound;
} RunePortalShortcutItem;
typedef void (*RunePortalShortcutSignal)(void *context, const char *session, const char *key,
                                         uint8_t phase, const char *activation_token);
void *rune_portal_hotkeys_open_set(RunePortalShortcutSignal, void *context, const char *app_id, int *status);
int rune_portal_hotkeys_bind_set(void *manager, RunePortalShortcutItem *items, size_t count, char **session);
void rune_portal_hotkeys_close_set(void *manager, const char *session);
void rune_portal_hotkeys_free(char *session);
#endif
#undef RUNE_HOTKEY_API

#ifdef __cplusplus
}
#endif
#endif
