#pragma once
#include <stdint.h>

typedef struct ProbeWindow ProbeWindow;
ProbeWindow *probe_open(int index, int xcb);
void *probe_display(ProbeWindow *);
uintptr_t probe_window(ProbeWindow *);
int probe_supports_alpha(ProbeWindow *);
void probe_check_window(ProbeWindow *, uint32_t rgb);
void probe_close(ProbeWindow *);

void probe_start(void);
void probe_check_context(void);
void probe_finish(void);
