#pragma once

#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// The string is valid only until the callback returns. Unsupported
// container types have no callback.
enum {
    RUNE_DESKTOP_BOOL = 1, RUNE_DESKTOP_SIGNED, RUNE_DESKTOP_UNSIGNED,
    RUNE_DESKTOP_DOUBLE, RUNE_DESKTOP_STRING
};
typedef void (*RuneLinuxSettingCallback)(uint64_t id, int kind, int64_t signedValue,
                                        uint64_t unsignedValue, double real, const char *string);

void rune_linux_desktop_setting_watch(uint64_t id, const char *group, const char *key,
                                      RuneLinuxSettingCallback callback);
void rune_linux_desktop_setting_unwatch(uint64_t id);

#ifdef __cplusplus
}
#endif
