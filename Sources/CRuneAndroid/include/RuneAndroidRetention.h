#ifndef RUNE_ANDROID_RETENTION_H
#define RUNE_ANDROID_RETENTION_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif
uint64_t rune_android_activity_token(void *activity, int32_t attaching);
void rune_android_activity_claimed(void *activity, uint64_t token);
int32_t rune_android_watch_parked(uint64_t token, void (*expired)(uint64_t));
void rune_android_unwatch_parked(uint64_t token);
#ifdef __cplusplus
}
#endif
#endif
