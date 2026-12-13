#pragma once
#include <stdint.h>

/* A private event queue on the GTK display. Only the UI thread may call these. */
typedef struct RuneSessionLock RuneSessionLock;
typedef struct RuneSessionSurface RuneSessionSurface;
typedef enum { RuneSessionLocked, RuneSessionFinished, RuneSessionUnlocked } RuneSessionEventKind;
typedef struct { uint64_t lock_id; RuneSessionEventKind kind; } RuneSessionEvent;
typedef struct { uint32_t serial, width, height; } RuneSessionConfigure;
typedef enum { RuneLockRead, RuneLockRetry, RuneLockTimeout, RuneLockError } RuneLockReadResult;

RuneSessionLock *rune_session_lock_open(void *display);
int rune_session_lock_supported(RuneSessionLock *);
int rune_session_lock_failed(RuneSessionLock *);
void rune_session_lock_request(RuneSessionLock *, uint64_t id);
void rune_session_lock_destroy(RuneSessionLock *, uint64_t id, int held);
void rune_session_lock_sync(RuneSessionLock *, uint64_t id);
void rune_session_lock_cancel_sync(RuneSessionLock *, uint64_t id);
int rune_session_lock_pending(RuneSessionLock *);
int rune_session_lock_dispatch(RuneSessionLock *);
int rune_session_lock_next(RuneSessionLock *, RuneSessionEvent *event);
int rune_session_lock_flush(RuneSessionLock *); /* 0 flushed, 1 would block, -1 failed */
RuneLockReadResult rune_session_lock_read(RuneSessionLock *, int milliseconds, int write);
void rune_session_lock_close(RuneSessionLock *);
void rune_session_lock_forget(RuneSessionLock *); /* display already closed */

/* The window and output must belong to the same display used in open(). */
uint32_t rune_session_output_id(void *output);
RuneSessionSurface *rune_session_surface_new(RuneSessionLock *, uint64_t id, void *surface, void *output);
int rune_session_surface_configure(RuneSessionSurface *, RuneSessionConfigure *configure);
int rune_session_surface_ack(RuneSessionSurface *, uint32_t serial);
void rune_session_surface_destroy(RuneSessionSurface *, int local_only);
