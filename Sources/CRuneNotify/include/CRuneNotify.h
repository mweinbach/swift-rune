#ifndef RUNE_NOTIFY_H
#define RUNE_NOTIFY_H

#include <stddef.h>
#include <stdint.h>
#include "RuneNotifyLinuxFocus.h"
#if defined(__ANDROID__)
#include "RuneNotifyAndroid.h"
#endif

#ifdef _WIN32
#include "RuneNotifyWindows.h"
#endif

#ifdef __cplusplus
extern "C" {
#endif

#if defined(__wasi__) && defined(RUNE_BROWSER_TEXT)
int32_t rune_browser_notifications(int32_t op, uint32_t token, const uint8_t *payload,
                                   size_t size, const uint8_t *icon, size_t icon_size,
                                   const uint8_t *image, size_t image_size);
int32_t rune_browser_notifications_read(uint8_t *output, size_t size);
#endif

#if defined(__linux__) && !defined(__ANDROID__)
typedef struct RuneNotifyLinux RuneNotifyLinux;
typedef struct RuneNotifyLinuxMessage RuneNotifyLinuxMessage;
enum RuneNotifyLinuxEventKind {
    RUNE_NOTIFY_CLOSED, RUNE_NOTIFY_ACTION, RUNE_NOTIFY_REPLIED,
    RUNE_NOTIFY_SERVER_GONE, RUNE_NOTIFY_ACTIVATION_TOKEN,
    RUNE_NOTIFY_PORTAL_TOKEN, RUNE_NOTIFY_PORTAL_ACTION,
    RUNE_NOTIFY_FDO_OWNER, RUNE_NOTIFY_PORTAL_OWNER, RUNE_NOTIFY_BUS_CLOSED
};
typedef void (*RuneNotifyLinuxEvent)(RuneNotifyLinux *client, int kind, const char *owner, uint32_t number, const char *value);
RuneNotifyLinux *rune_notify_linux_connect(RuneNotifyLinuxEvent event);
void rune_notify_linux_disconnect(RuneNotifyLinux *client);
int rune_notify_linux_connected(RuneNotifyLinux *client);
int rune_notify_linux_available(RuneNotifyLinux *client);
/* Probe on the notification worker. 1 ready, 0 unavailable, -1 denied.
   Failed delivery can additionally return 2 for a transient RPC error. */
int rune_notify_linux_probe(RuneNotifyLinux *client, int try_portal);
int rune_notify_linux_status(RuneNotifyLinux *client);
int rune_notify_linux_is_portal(RuneNotifyLinux *client);
uint32_t rune_notify_linux_portal_version(RuneNotifyLinux *client);
RuneNotifyLinuxMessage *rune_notify_linux_message(const char *name, const char *desktop_entry,
    const char *icon, const char *title, const char *body, uint8_t urgency,
    int silent, const char *sound, const char *category);
void rune_notify_linux_action(RuneNotifyLinuxMessage *message, const char *key,
                              const char *label, const char *reply_placeholder);
uint32_t rune_notify_linux_post(RuneNotifyLinux *client, RuneNotifyLinuxMessage *message,
    const char *prior_owner, uint32_t prior_number, char **posted_owner);
int rune_notify_linux_remove(RuneNotifyLinux *client, const char *owner, uint32_t number);
int rune_notify_linux_portal_post(RuneNotifyLinux *client, const char *id, const char *title,
    const char *body, const char *default_action, const char *const *button_labels,
    const char *const *button_actions, size_t button_count, const char *sound);
int rune_notify_linux_portal_post_options(RuneNotifyLinux *client, const char *id, const char *title,
    const char *body, const char *default_action, const char *const *button_labels,
    const char *const *button_actions, size_t button_count, const char *sound,
    const char *priority, const char *category);
void rune_notify_linux_delivery_options(RuneNotifyLinuxMessage *message, int32_t timeout_ms, const char *group);
void rune_notify_linux_image_path(RuneNotifyLinuxMessage *message, const char *path);
void rune_notify_linux_image_rgba(RuneNotifyLinuxMessage *message, int width, int height,
                                  const uint8_t *pixels, size_t count);
int rune_notify_linux_portal_remove(RuneNotifyLinux *client, const char *id);
void rune_notify_linux_message_free(RuneNotifyLinuxMessage *message);
void rune_notify_linux_free_string(char *value);
#endif

#ifdef __cplusplus
}
#endif
#endif
