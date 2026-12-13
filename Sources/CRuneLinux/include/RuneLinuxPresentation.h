#pragma once
#include <stdbool.h>
#include <stdint.h>
#include "RuneLinuxOverlay.h"

typedef struct RuneLinuxPresentation RuneLinuxPresentation;
typedef struct {
    uint64_t sequence;
    double at;
    bool presented, hasClock, frameCallback;
} RuneLinuxPresented;

// One private queue on a borrowed SDL or GDK connection. No global listeners
// are installed until a runtime requests a presentation callback.
RuneLinuxPresentation *rune_linux_presentation_open(uint32_t window_id);
RuneLinuxPresentation *rune_overlay_presentation_open(RuneLinuxOverlay *overlay);
void rune_linux_presentation_close(RuneLinuxPresentation *source);
void rune_linux_presentation_reset(RuneLinuxPresentation *source);
uint64_t rune_linux_presentation_request(RuneLinuxPresentation *source, bool allow_frame, bool *frame_callback);
bool rune_linux_presentation_pending(RuneLinuxPresentation *source);
int rune_linux_presentation_poll(RuneLinuxPresentation *source, RuneLinuxPresented *result);

// Translate a Wayland presentation-time clock sample into the host monotonic domain.
bool rune_linux_presentation_translate(double now, int64_t clock_sec, int64_t clock_nsec,
    uint32_t sec_hi, uint32_t sec_lo, uint32_t nsec, double *out);
