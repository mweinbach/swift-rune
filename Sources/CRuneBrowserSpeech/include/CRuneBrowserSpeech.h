#pragma once
#include <stdint.h>
#include <stddef.h>

int32_t rune_browser_speech(int32_t command, uint32_t instance, uint32_t low, uint32_t high,
                            const uint8_t *payload, size_t count);
int32_t rune_browser_speech_read(uint8_t *buffer, size_t count);
