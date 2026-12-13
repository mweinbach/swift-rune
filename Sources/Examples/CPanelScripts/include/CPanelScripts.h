#pragma once
#include <stddef.h>

typedef struct {
    const char *group;
    const char *path;
    const unsigned char *bytes;
    size_t size;
} RunePanelModule;

const RunePanelModule *rune_panel_modules(size_t *count);
