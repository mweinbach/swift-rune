#include "CRuneBrowserSpeech.h"

#if defined(__wasi__) && defined(RUNE_BROWSER_TEXT)
__attribute__((import_module("rune_speech"), import_name("command")))
extern int32_t speech_host(int32_t, uint32_t, uint32_t, uint32_t, const uint8_t *, size_t);

__attribute__((import_module("rune_speech"), import_name("read")))
extern int32_t speech_host_read(uint8_t *, size_t);

int32_t rune_browser_speech(int32_t command, uint32_t instance, uint32_t low, uint32_t high,
                            const uint8_t *payload, size_t count) {
    return speech_host(command, instance, low, high, payload, count);
}

int32_t rune_browser_speech_read(uint8_t *buffer, size_t count) {
    return speech_host_read(buffer, count);
}
#endif
