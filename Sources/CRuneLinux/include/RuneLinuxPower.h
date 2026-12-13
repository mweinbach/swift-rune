#pragma once
#include <stdint.h>

typedef struct RuneLinuxPower RuneLinuxPower;
/* lock_change distinguishes session LockedHint from PrepareForSleep. */
typedef void (*RuneLinuxPowerSignal)(void *context, int32_t lock_change, int32_t value);
typedef void (*RuneLinuxPowerDrop)(void *context);
/* The worker owns context until drop only if start returns a non-null watch. */
RuneLinuxPower *rune_linux_power_start(void *context, RuneLinuxPowerSignal signal, RuneLinuxPowerDrop drop);
void rune_linux_power_stop(RuneLinuxPower *watch);

/* A single serial worker owns the connection and its last successful backend.
 * The query returns the wire unit and sets value only for a valid reading. */
typedef struct RuneLinuxIdleSession RuneLinuxIdleSession;
typedef enum RuneLinuxIdleUnit {
    RuneLinuxIdleUnavailable, RuneLinuxIdleMilliseconds, RuneLinuxIdleSeconds
} RuneLinuxIdleUnit;
RuneLinuxIdleSession *rune_linux_idle_create(void);
RuneLinuxIdleUnit rune_linux_idle_query(RuneLinuxIdleSession *session, uint64_t *value);
void rune_linux_idle_destroy(RuneLinuxIdleSession *session);
