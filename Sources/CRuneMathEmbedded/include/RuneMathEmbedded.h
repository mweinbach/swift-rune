#ifndef RUNE_MATH_EMBEDDED_H
#define RUNE_MATH_EMBEDDED_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(__wasi__) && defined(RUNE_BROWSER_ASSETS)
// Canvas2D reads each batch synchronously. No JS reference to reactor memory
// is retained across calls or across a wasm memory growth.
int32_t rune_math_canvas(uint32_t phase, uint32_t width, uint32_t height, float em_px,
                         const uint32_t *words, size_t count, uint8_t *output);
#elif defined(__wasi__)
// Both raw DEFLATE resources have static lifetime in the application module.
const uint8_t *rune_ratex_deflate(size_t *length);
const uint8_t *rune_katex_deflate(size_t *length);
#endif

#ifdef __cplusplus
}
#endif
#endif
