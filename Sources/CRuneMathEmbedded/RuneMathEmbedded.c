#include "include/RuneMathEmbedded.h"

#if defined(__wasi__) && defined(RUNE_BROWSER_ASSETS)
__attribute__((import_module("rune_text"), import_name("mathCanvas")))
extern int32_t rune_host_math_canvas(uint32_t phase, uint32_t width, uint32_t height, float em_px,
                                     const uint32_t *words, size_t count, uint8_t *output);

int32_t rune_math_canvas(uint32_t phase, uint32_t width, uint32_t height, float em_px,
                         const uint32_t *words, size_t count, uint8_t *output) {
    return rune_host_math_canvas(phase, width, height, em_px, words, count, output);
}
#elif defined(__wasi__)
// Standalone WASI commands have neither browser fetch nor a preopened resource
// directory. Keep the compressed desktop resources in the command module.
#if defined(__clang__)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc23-extensions"
#endif

static const uint8_t ratex_wasm[] = {
#embed "../RuneKit/Resources/Math/ratex-math.wasm.deflate"
};
static const uint8_t katex_fonts[] = {
#embed "../RuneKit/Resources/Math/katex-fonts.pack.deflate"
};

#if defined(__clang__)
#pragma clang diagnostic pop
#endif

const uint8_t *rune_ratex_deflate(size_t *length) {
    *length = sizeof(ratex_wasm);
    return ratex_wasm;
}

const uint8_t *rune_katex_deflate(size_t *length) {
    *length = sizeof(katex_fonts);
    return katex_fonts;
}
#endif
