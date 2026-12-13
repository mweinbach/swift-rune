#include "CRuneNotify.h"

#if defined(__wasi__) && defined(RUNE_BROWSER_TEXT)
__attribute__((import_module("rune_text"), import_name("notifications")))
extern int32_t rune_notify_host(int32_t, uint32_t, const uint8_t *, size_t,
                               const uint8_t *, size_t, const uint8_t *, size_t);
__attribute__((import_module("rune_text"), import_name("notificationsRead")))
extern int32_t rune_notify_host_read(uint8_t *, size_t);

int32_t rune_browser_notifications(int32_t op, uint32_t token, const uint8_t *payload,
                                   size_t size, const uint8_t *icon, size_t icon_size,
                                   const uint8_t *image, size_t image_size) {
    return rune_notify_host(op, token, payload, size, icon, icon_size, image, image_size);
}

int32_t rune_browser_notifications_read(uint8_t *output, size_t size) {
    return rune_notify_host_read(output, size);
}
#endif
