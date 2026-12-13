#include "CRuneAndroid.h"
#include "AndroidKeyBase.h"

static _Thread_local uint32_t key_base;

uint32_t rune_android_exchange_key_base(uint32_t current) {
    const uint32_t previous = key_base;
    key_base = current;
    return previous;
}

uint32_t rune_android_key_base(void) { return key_base; }
