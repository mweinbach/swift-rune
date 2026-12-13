// crates/rune/src/platform/macos/launch.rs
#include "CRuneAppKit.h"
#if defined(__APPLE__)
#include <TargetConditionals.h>
#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <mach/mach.h>
#import <mach/task_policy.h>
#import <pthread.h>
#import <pthread/qos.h>
#if __has_include(<bsm/audit.h>)
#include <bsm/audit.h>
#endif

int32_t rune_app_has_graphic_access(void) {
#if __has_include(<bsm/audit.h>)
    // The presence of a window server alone does not entitle a daemon or
    // an SSH session to the foreground role of a graphical launch.
    struct auditinfo_addr info = {0};
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    int result = getaudit_addr(&info, (int)sizeof(info));
#pragma clang diagnostic pop
    // AU_SESSION_FLAG_HAS_GRAPHIC_ACCESS from bsm/audit_session.h.
    return result == 0 && (info.ai_flags & 0x0010) != 0;
#else
    return 0;
#endif
}

int32_t rune_app_current_task_role(void) {
    task_category_policy_data_t policy = {0};
    mach_msg_type_number_t count = TASK_CATEGORY_POLICY_COUNT;
    boolean_t get_default = FALSE;
    if (task_policy_get(mach_task_self(), TASK_CATEGORY_POLICY, (task_policy_t)&policy,
                        &count, &get_default) != KERN_SUCCESS) return -1;
    return policy.role;
}

double rune_mac_system_idle_seconds(void) {
    return CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState,
                                                 kCGAnyInputEventType);
}

int32_t rune_app_set_task_role(int32_t role) {
    task_category_policy_data_t policy = { .role = role };
    return task_policy_set(mach_task_self(), TASK_CATEGORY_POLICY, (task_policy_t)&policy,
                           TASK_CATEGORY_POLICY_COUNT) == KERN_SUCCESS;
}

uint32_t rune_app_current_thread_qos(int32_t *relative_priority) {
    qos_class_t qos = QOS_CLASS_UNSPECIFIED;
    int relative = 0;
    int result = pthread_get_qos_class_np(pthread_self(), &qos, &relative);
    if (relative_priority) *relative_priority = result ? 0 : relative;
    return result ? 0 : (uint32_t)qos;
}

int32_t rune_app_set_thread_qos(uint32_t qos, int32_t relative_priority) {
    return pthread_set_qos_class_self_np((qos_class_t)qos, relative_priority) == 0;
}

int32_t rune_app_has_window_server_session(void) {
    CFDictionaryRef session = CGSessionCopyCurrentDictionary();
    if (!session) return 0;
    CFRelease(session);
    return 1;
}

void rune_app_warm_symbol_images(void) {
    @autoreleasepool {
        if (@available(macOS 11.0, *)) {
            (void)[NSImage imageWithSystemSymbolName:@"info.circle" accessibilityDescription:nil];
        }
    }
}
#endif
#endif
