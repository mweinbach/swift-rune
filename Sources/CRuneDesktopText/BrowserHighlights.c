#if defined(__wasi__) && defined(RUNE_BROWSER_ASSETS)
#include "RuneDesktopText.h"

__attribute__((import_module("rune_text"), import_name("highlights")))
extern int32_t rune_host_highlights(int32_t instance, int32_t op, int32_t a, int32_t b,
                                    int32_t c, uint8_t *buffer, int32_t length);

int32_t rune_browser_highlights(int32_t instance, int32_t op, int32_t a, int32_t b,
                                int32_t c, uint8_t *buffer, int32_t length) {
    return rune_host_highlights(instance, op, a, b, c, buffer, length);
}
#endif
