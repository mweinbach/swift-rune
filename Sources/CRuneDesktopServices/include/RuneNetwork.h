#ifndef RUNE_NETWORK_H
#define RUNE_NETWORK_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(__linux__) && !defined(__ANDROID__)
int rune_network_open_routes(void);
int rune_network_drain_routes(int fd);
#elif defined(_WIN32)
typedef struct RuneNetworkPath {
    uint32_t interface_type;
    int32_t level, cost;
    uint8_t has_route, up, connected, roaming, over_limit, approaching_limit;
} RuneNetworkPath;

typedef struct RuneNetworkWatch RuneNetworkWatch;
typedef void (*RuneNetworkWake)(void *);
RuneNetworkPath rune_network_path(void);
RuneNetworkWatch *rune_network_start(RuneNetworkWake wake, void *context);
void rune_network_stop(RuneNetworkWatch *watch);
#endif

#ifdef __cplusplus
}
#endif
#endif
