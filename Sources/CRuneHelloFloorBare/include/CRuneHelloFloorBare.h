#ifndef C_RUNE_HELLO_FLOOR_BARE_H
#define C_RUNE_HELLO_FLOOR_BARE_H

#ifdef __cplusplus
extern "C" {
#endif

/* Call on the entry thread. Runs until the measurement window is closed. */
int rune_hello_floor_bare(const char *api, const char *step);

#ifdef __cplusplus
}
#endif
#endif
