#if defined(__wasi__) && defined(RUNE_BROWSER_TEXT)
#include "RuneDesktopText.h"

__attribute__((import_module("rune_text"), import_name("intl")))
extern int32_t rune_host_intl(int32_t op, const uint8_t *tag, size_t tag_len,
                              const uint8_t *input, size_t input_len, int32_t digits,
                              uint8_t *output, size_t capacity);

int32_t rune_browser_intl(int32_t op, const uint8_t *tag, size_t tag_len,
                          const uint8_t *input, size_t input_len, int32_t digits,
                          uint8_t *output, size_t capacity) {
    return rune_host_intl(op, tag, tag_len, input, input_len, digits, output, capacity);
}
#endif
