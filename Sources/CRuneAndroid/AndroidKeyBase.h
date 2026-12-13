#ifndef RUNE_ANDROID_KEY_BASE_H
#define RUNE_ANDROID_KEY_BASE_H
#include <stdint.h>

// Preserve the public callback layout and scope the active layout base
// to its keyboard event, including nested calls from app handlers.
uint32_t rune_android_exchange_key_base(uint32_t current);

#endif
