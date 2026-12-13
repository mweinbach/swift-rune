#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif
typedef struct SharedArrayProbe SharedArrayProbe;
SharedArrayProbe *shared_probe_create(int32_t high, uint32_t low);
void shared_probe_destroy(SharedArrayProbe *probe);
void *shared_probe_device(SharedArrayProbe *probe);
void *shared_probe_context(SharedArrayProbe *probe);
void *shared_probe_d3d11(SharedArrayProbe *probe, int32_t dxgi, int shared);
void *shared_probe_d3d12(SharedArrayProbe *probe, int32_t dxgi);
void *shared_probe_handle(SharedArrayProbe *probe);
void shared_probe_close(void *handle);
#ifdef __cplusplus
}
#endif
