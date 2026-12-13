#ifndef RUNE_NOTIFY_TOAST_H
#define RUNE_NOTIFY_TOAST_H

#include "RuneNotifyActivation.h"
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Presentation modes are normal (0), silent notification-center delivery (1),
   or high priority (2). Return an HRESULT. The callback context must outlive the toast. */
int32_t rune_notify_windows_show(const wchar_t *app_id, const wchar_t *xml, const wchar_t *tag,
                                 int presentation, RuneNotifyActivation activate, void *context);
/* Group and media support. Input strings are borrowed for this call only. */
int32_t rune_notify_windows_show_options(const wchar_t *app_id, const wchar_t *xml,
    const wchar_t *tag, const wchar_t *group, const wchar_t *id, uint32_t id_length,
    int presentation, int64_t ttl_100ns, RuneNotifyActivation activate, void *context);
/* Cancel in-process clicks immediately and enqueue handler detachment and
   history removal on the shared WinRT apartment. Strings are copied before return. */
int32_t rune_notify_windows_remove(const wchar_t *app_id, const wchar_t *tag);
int32_t rune_notify_windows_remove_tags(const wchar_t *app_id, const wchar_t *const *tags, size_t count);
int32_t rune_notify_windows_remove_group(const wchar_t *app_id, const wchar_t *group);
/* Called synchronously on the WinRT worker for each history entry. Copy any
   strings needed after the callback. The context is borrowed until this call returns. */
typedef void (*RuneNotifyToastSummary)(void *context, const wchar_t *id, uint32_t id_length,
                                      const wchar_t *group, const wchar_t *title);
int32_t rune_notify_windows_delivered(const wchar_t *app_id, RuneNotifyToastSummary callback, void *context);
/* Returns WinRT NotificationSetting (0..4) for app_id, or -1 if unavailable/error. */
int32_t rune_notify_windows_setting(const wchar_t *app_id);
uint32_t rune_notify_windows_set_click_retention(uint32_t limit);

#ifdef __cplusplus
}
#endif
#endif
