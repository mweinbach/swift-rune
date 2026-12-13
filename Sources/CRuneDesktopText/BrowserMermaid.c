#if defined(__wasi__) && defined(RUNE_BROWSER_ASSETS)
#include "RuneDesktopText.h"

__attribute__((import_module("rune_text"), import_name("mermaid")))
extern int32_t rune_host_mermaid(int32_t op, uint64_t argument,
                                const uint8_t *source, int32_t source_length,
                                const uint8_t *style, int32_t style_length,
                                uint8_t *out, int32_t capacity);

int32_t rune_browser_mermaid(int32_t op, uint64_t argument,
                            const uint8_t *source, int32_t source_length,
                            const uint8_t *style, int32_t style_length,
                            uint8_t *out, int32_t capacity) {
    return rune_host_mermaid(op, argument, source, source_length, style, style_length, out, capacity);
}
#endif
