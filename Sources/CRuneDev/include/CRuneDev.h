#ifndef CRUNE_DEV_H
#define CRUNE_DEV_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Development child. Both argv and env are NULL-terminated UTF-8 arrays.
   The first argv entry is the executable. The child owns a process group
   and inherits stdio. Stop is idempotent. Destroy releases the handle. */
typedef struct RuneDevProcess RuneDevProcess;
RuneDevProcess *rune_dev_spawn(const char *const *argv, const char *const *env,
                               const char *directory, int interactive, int *error_code);
uint32_t rune_dev_pid(const RuneDevProcess *child);
/* 1 exited, 0 running, negative on system error. */
int rune_dev_try_wait(RuneDevProcess *child, int *status);
void rune_dev_stop(RuneDevProcess *child, uint32_t grace_ms);
void rune_dev_destroy(RuneDevProcess *child);
int rune_dev_is_tty(int fd);

/* Install only while the CLI event loop is active. */
int rune_dev_begin_interrupts(void);
int rune_dev_interrupted(void);
void rune_dev_end_interrupts(void);

/* Ephemeral loopback socket for the desktop SAVE/OK protocol. */
typedef struct RuneDevControl RuneDevControl;
RuneDevControl *rune_dev_control_open(uint16_t *port, int *error_code);
int rune_dev_control_save(RuneDevControl *control, uint32_t timeout_ms);
void rune_dev_control_close(RuneDevControl *control);

typedef struct RuneDevPeer RuneDevPeer;
RuneDevPeer *rune_dev_peer_connect(const char *host, uint16_t port);
int rune_dev_peer_wait_for_save(RuneDevPeer *peer);
int rune_dev_peer_reply(RuneDevPeer *peer, int saved);
void rune_dev_peer_close(RuneDevPeer *peer);

/* Host-side transport for mobile inspection on Windows. The port is
   input/output (zero picks an ephemeral port), and only loopback is used.
   Close accepted peers independently of the listener. */
RuneDevControl *rune_dev_inspect_listen(int ipv6, uint16_t *port, int *error_code);
RuneDevPeer *rune_dev_inspect_accept(RuneDevControl *control, uint32_t timeout_ms);

/* Inspector tunnels are restricted to literal ::1 and 127.0.0.1. The client
   sends one request before reading, and closes with rune_dev_peer_close. */
RuneDevPeer *rune_dev_inspect_connect(int ipv6, uint16_t port);
int rune_dev_inspect_write(RuneDevPeer *peer, const uint8_t *bytes, int size);
int rune_dev_inspect_read(RuneDevPeer *peer, void *bytes, int size, uint32_t timeout_ms);

#ifdef __cplusplus
}
#endif
#endif
