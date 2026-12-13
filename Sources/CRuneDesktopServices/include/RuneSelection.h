#ifndef RUNE_SELECTION_H
#define RUNE_SELECTION_H
/* A dedicated connection for the direct clipboard API without a live SDL
   window. Open, service and close a connection on its owning worker thread.
   The hosted GTK and focused Wayland devices keep their own event thread. */
#if defined(__linux__) && !defined(__ANDROID__)
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct RuneSelection RuneSelection;
struct RuneMimeData;
int rune_desktop_linux_has_host(void);
RuneSelection *rune_selection_open(void);
/* Do not open an X11 board if the host can already provide wl_data_device. */
RuneSelection *rune_selection_open_preferred(int window_device_ready);
int rune_selection_data_control(const RuneSelection *);
int rune_selection_owns(RuneSelection *, int primary);
/* One-shot XWayland PRIMARY fallback for a window-device miss. */
struct RuneMimeData *rune_selection_read_x11_primary(const char *mime);
int rune_selection_alive(RuneSelection *);
int rune_selection_pump(RuneSelection *);
void rune_selection_close(RuneSelection *);
int64_t rune_selection_revision(RuneSelection *);
int64_t rune_selection_write(RuneSelection *, int primary, const struct RuneMimeData *, int secret);
struct RuneMimeData *rune_selection_read(RuneSelection *, int primary, const char *only, int names_only);
int rune_selection_clear(RuneSelection *, int primary, int64_t expected);
#ifdef __cplusplus
}
#endif
#endif
#endif
