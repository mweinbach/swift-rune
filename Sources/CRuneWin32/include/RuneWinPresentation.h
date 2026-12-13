#pragma once
#include <stdint.h>

// Counter snapshot from one live DXGI swap chain. The clock pair is sampled
// immediately after reading the frame statistics, on the presenting thread.
typedef struct RuneWinFrameStatistics {
    uint32_t present_count, present_refresh_count, sync_refresh_count;
    int64_t sync_qpc_time, qpc_now, qpc_frequency;
} RuneWinFrameStatistics;
