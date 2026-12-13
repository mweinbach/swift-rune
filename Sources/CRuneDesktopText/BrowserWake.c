#if defined(__wasi__)
#include "RuneDesktopText.h"

#if defined(RUNE_BROWSER_TEXT)
__attribute__((import_module("rune_text"), import_name("appBadge")))
extern int32_t rune_host_app_badge(uint32_t count);

int32_t rune_browser_app_badge(uint32_t count) { return rune_host_app_badge(count); }

__attribute__((import_module("rune_text"), import_name("wake")))
extern void rune_host_wake(double seconds);
__attribute__((import_module("rune_text"), import_name("timezoneOffset")))
extern double rune_host_timezone_offset(double epoch_milliseconds);

/* Debug reactors need the page path and one stored snapshot during app
   construction, before setup can publish any work. A null key asks for the
   path. The second call copies the sized result into fresh WASM memory. */
__attribute__((import_module("rune_text"), import_name("devStateLength")))
extern int32_t rune_host_dev_state_length(const char *key, size_t length);
__attribute__((import_module("rune_text"), import_name("devStateRead")))
extern int32_t rune_host_dev_state_read(uint8_t *out, size_t length);

int32_t rune_browser_dev_state_length(const char *key, size_t length) {
    return rune_host_dev_state_length(key, length);
}

int32_t rune_browser_dev_state_read(uint8_t *out, size_t length) {
    return rune_host_dev_state_read(out, length);
}

__attribute__((import_module("rune_text"), import_name("storageOp")))
extern int32_t rune_host_storage_op(int32_t, const char *, size_t, const char *, size_t, uint32_t *);
__attribute__((import_module("rune_text"), import_name("storageRead")))
extern int32_t rune_host_storage_read(uint8_t *, size_t);
__attribute__((import_module("rune_text"), import_name("storageRequest")))
extern int32_t rune_host_storage_request(int32_t, uint32_t);

int32_t rune_browser_storage_op(int32_t op, const char *key, size_t key_len,
                                const char *value, size_t value_len, uint32_t *size) {
    return rune_host_storage_op(op, key, key_len, value, value_len, size);
}
int32_t rune_browser_storage_read(uint8_t *output, size_t length) {
    return rune_host_storage_read(output, length);
}
int32_t rune_browser_storage_request(int32_t op, uint32_t token) {
    return rune_host_storage_request(op, token);
}

__attribute__((import_module("rune_text"), import_name("compareNames")))
extern int32_t rune_host_compare_names(const char *a, size_t a_len, const char *b, size_t b_len,
                                       const char *language, size_t language_len);

int32_t rune_browser_compare_names(const char *a, size_t a_len, const char *b, size_t b_len,
                                    const char *language, size_t language_len) {
    return rune_host_compare_names(a, a_len, b, b_len, language, language_len);
}

double rune_browser_timezone_offset(double epoch_milliseconds) {
    return rune_host_timezone_offset(epoch_milliseconds);
}
#endif

void rune_browser_host_wake(double seconds) {
#if defined(RUNE_BROWSER_TEXT)
    rune_host_wake(seconds);
#else
    (void)seconds;
#endif
}
#endif
