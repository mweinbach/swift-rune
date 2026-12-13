#ifndef RUNE_INSPECT_PIPE_H
#define RUNE_INSPECT_PIPE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneInspectListener RuneInspectListener;

// The first instance is claimed synchronously. Only the listener thread
// calls accept. stop is safe from any thread even during ConnectNamedPipe.
RuneInspectListener *rune_inspect_pipe_start(const uint16_t *name, uint32_t *error);
void rune_inspect_pipe_stop(RuneInspectListener *listener);
void rune_inspect_pipe_destroy(RuneInspectListener *listener);
void *rune_inspect_pipe_accept(RuneInspectListener *listener);
void rune_inspect_pipe_close(void *pipe);
// read returns -1 on timeout and 0 on EOF. write returns 0 on failure.
int32_t rune_inspect_pipe_read(void *pipe, void *buffer, uint32_t length);
int32_t rune_inspect_pipe_write(void *pipe, const void *buffer, uint32_t length);

#ifdef __cplusplus
}
#endif
#endif
