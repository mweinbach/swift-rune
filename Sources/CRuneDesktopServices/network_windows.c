#if defined(_WIN32)
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0601
#endif
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <string.h>
#include <windows.h>
#include <iphlpapi.h>
#include <netioapi.h>
#include <stdlib.h>
#include "RuneNetwork.h"

// The connectivity hint was added after route notifications. It may be
// absent from the host's IP Helper DLL or from the build SDK.
typedef struct {
    INT32 level, cost;
    BOOLEAN approaching_limit, over_limit, roaming;
} RuneConnectivityHint;
typedef DWORD (WINAPI *RuneGetNetworkHint)(RuneConnectivityHint *);

static DWORD best_interface(void) {
    DWORD index = 0;
    SOCKADDR_IN v4 = {0};
    v4.sin_family = AF_INET;
    v4.sin_addr.s_addr = 0x01010101;
    // These are local route lookups. No packets are sent to either address.
    if (GetBestInterfaceEx((SOCKADDR *)&v4, &index) == NO_ERROR && index) return index;
    SOCKADDR_IN6 v6 = {0};
    v6.sin6_family = AF_INET6;
    const BYTE address[16] = {
        0x26, 0x06, 0x47, 0x00, 0x47, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 0x11, 0x11
    };
    memcpy(&v6.sin6_addr, address, sizeof(address));
    return GetBestInterfaceEx((SOCKADDR *)&v6, &index) == NO_ERROR ? index : 0;
}

RuneNetworkPath rune_network_path(void) {
    RuneNetworkPath path = {0};
    MIB_IF_ROW2 row = {0};
    row.InterfaceIndex = best_interface();
    if (row.InterfaceIndex == 0 || GetIfEntry2(&row) != NO_ERROR) return path;
    path.has_route = 1;
    path.interface_type = row.Type;
    path.up = row.OperStatus == IfOperStatusUp;
    path.connected = row.MediaConnectState == MediaConnectStateConnected;
    HMODULE ip = GetModuleHandleW(L"iphlpapi.dll");
    if (ip) {
        RuneGetNetworkHint get_hint = (RuneGetNetworkHint)(void *)
            GetProcAddress(ip, "GetNetworkConnectivityHint");
        RuneConnectivityHint hint = {0};
        if (get_hint && get_hint(&hint) == NO_ERROR) {
            path.level = hint.level;
            path.cost = hint.cost;
            path.roaming = hint.roaming;
            path.over_limit = hint.over_limit;
            path.approaching_limit = hint.approaching_limit;
        }
    }
    return path;
}

struct RuneNetworkWatch {
    HANDLE route, interface_change;
    SRWLOCK lock;
    RuneNetworkWake wake;
    void *context;
};

static void signal_change(RuneNetworkWatch *watch) {
    AcquireSRWLockShared(&watch->lock);
    if (watch->wake) watch->wake(watch->context);
    ReleaseSRWLockShared(&watch->lock);
}

static VOID WINAPI route_changed(PVOID ctx, PMIB_IPFORWARD_ROW2 row, MIB_NOTIFICATION_TYPE kind) {
    (void)row;
    (void)kind;
    signal_change((RuneNetworkWatch *)ctx);
}

static VOID WINAPI interface_changed(PVOID ctx, PMIB_IPINTERFACE_ROW row, MIB_NOTIFICATION_TYPE kind) {
    (void)row;
    (void)kind;
    signal_change((RuneNetworkWatch *)ctx);
}

RuneNetworkWatch *rune_network_start(RuneNetworkWake wake, void *context) {
    RuneNetworkWatch *watch = calloc(1, sizeof(*watch));
    if (!watch) return NULL;
    InitializeSRWLock(&watch->lock);
    watch->wake = wake;
    watch->context = context;
    if (NotifyRouteChange2(AF_UNSPEC, route_changed, watch, FALSE, &watch->route) != NO_ERROR)
        watch->route = NULL;
    if (NotifyIpInterfaceChange(AF_UNSPEC, interface_changed, watch, FALSE, &watch->interface_change) != NO_ERROR)
        watch->interface_change = NULL;
    if (!watch->route && !watch->interface_change) {
        free(watch);
        return NULL;
    }
    return watch;
}

// Cancelling a registration waits for outstanding callbacks. Never call
// this function from the IP Helper callback itself.
void rune_network_stop(RuneNetworkWatch *watch) {
    if (!watch) return;
    AcquireSRWLockExclusive(&watch->lock);
    watch->wake = NULL;
    watch->context = NULL;
    ReleaseSRWLockExclusive(&watch->lock);
    int stopped = 1;
    if (watch->route && CancelMibChangeNotify2(watch->route) != NO_ERROR) stopped = 0;
    if (watch->interface_change && CancelMibChangeNotify2(watch->interface_change) != NO_ERROR)
        stopped = 0;
    // A failed cancellation must leave the detached context alive for the OS.
    if (stopped) free(watch);
}
#endif
