#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* All enumeration callbacks borrow strings only for the synchronous call. A successful PulseAudio
 * query can contain only monitor sources. In that case the caller must not fabricate ALSA inputs. */
typedef void (*RunePulseSourceVisitor)(void *, const char *name, const char *description,
                                      uint32_t rate, uint8_t channels, uint32_t monitor_of,
                                      const char *monitor_name);
typedef void (*RuneAlsaHintVisitor)(void *, const char *name, const char *description, const char *io);
int rune_linux_pulse_sources(void *context, RunePulseSourceVisitor visitor, char *default_name, size_t capacity);
void rune_linux_alsa_hints(void *context, RuneAlsaHintVisitor visitor);

typedef struct RuneLinuxCapture RuneLinuxCapture;
/* A null device selects the server default. The capture handle is read and closed serially.
 * Either PulseAudio or ALSA may be unavailable at runtime. */
RuneLinuxCapture *rune_linux_capture_open(const char *device, uint32_t rate, uint16_t channels,
                                          int *pulse_code, int *alsa_code, char *error, size_t capacity);
int rune_linux_capture_is_pulse(RuneLinuxCapture *capture);
int rune_linux_capture_read(RuneLinuxCapture *capture, float *samples, uint32_t frames, char *error, size_t capacity);
void rune_linux_capture_close(RuneLinuxCapture *capture);

#ifdef __cplusplus
}
#endif
