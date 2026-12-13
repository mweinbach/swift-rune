#include "CRuneAppKit.h"
#if defined(__APPLE__)
#include <TargetConditionals.h>
#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <string.h>

// Clients set these attributes on NSApplication before querying individual
// NSViews. Keep any existing implementation on the actual application class.
static NSString *const manual = @"AXManualAccessibility";
static NSString *const enhanced = @"AXEnhancedUserInterface";
static char installed;

static int32_t identify(id name) {
    if (![name respondsToSelector:@selector(isEqualToString:)]) return -1;
    if ([name isEqualToString:manual]) return 0;
    if ([name isEqualToString:enhanced]) return 1;
    return -1;
}

int32_t rune_app_ax_workspace_active(void) {
    NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
    return ([workspace respondsToSelector:@selector(isVoiceOverEnabled)] && workspace.isVoiceOverEnabled)
        || ([workspace respondsToSelector:@selector(isSwitchControlEnabled)] && workspace.isSwitchControlEnabled);
}

typedef id (*AXNames)(id, SEL);
typedef id (*AXGet)(id, SEL, id);
typedef BOOL (*AXSettable)(id, SEL, id);
typedef void (*AXSet)(id, SEL, id, id);

// Add inherited methods locally. Replacing the returned Method directly would
// otherwise change the behavior of every other subclass of its owner.
static void installMethod(Class cls, SEL selector, const char *fallback, id block) {
    Method method = class_getInstanceMethod(cls, selector);
    IMP replacement = imp_implementationWithBlock(block);
    const char *types = method ? method_getTypeEncoding(method) : fallback;
    if (!class_addMethod(cls, selector, replacement, types)) {
        if (method) method_setImplementation(method, replacement);
        else imp_removeBlock(replacement);
    }
}

static IMP previous(Class cls, SEL selector) {
    Method method = class_getInstanceMethod(cls, selector);
    return method ? method_getImplementation(method) : NULL;
}

void rune_app_ax_install(void *application, RuneAXRead read, RuneAXSet write) {
    if (!application || !read || !write) return;
    id app = (__bridge id)application;
    Class cls = object_getClass(app);
    const char *kvo = "NSKVONotifying_";
    while (cls && !strncmp(class_getName(cls), kvo, strlen(kvo))) cls = class_getSuperclass(cls);
    if (!cls) return;

    SEL names = sel_registerName("accessibilityAttributeNames");
    SEL get = sel_registerName("accessibilityAttributeValue:");
    SEL settable = sel_registerName("accessibilityIsAttributeSettable:");
    SEL set = sel_registerName("accessibilitySetValue:forAttribute:");
    AXNames baseNames;
    AXGet baseGet;
    @synchronized (cls) {
        if (objc_getAssociatedObject(cls, &installed)) return;
        baseNames = (AXNames)previous(cls, names);
        baseGet = (AXGet)previous(cls, get);
        AXSettable baseSettable = (AXSettable)previous(cls, settable);
        AXSet baseSet = (AXSet)previous(cls, set);
        char boolTypes[] = { @encode(BOOL)[0], '@', ':', '@', 0 };
        installMethod(cls, settable, boolTypes, ^BOOL(id target, id name) {
            if (identify(name) >= 0) return YES;
            return baseSettable ? baseSettable(target, settable, name) : NO;
        });
        installMethod(cls, names, "@@:", ^id(id target) {
            NSArray *out = baseNames ? baseNames(target, names) : nil;
            if (!out) return @[manual, enhanced];
            if (![out containsObject:manual]) out = [out arrayByAddingObject:manual];
            if (![out containsObject:enhanced]) out = [out arrayByAddingObject:enhanced];
            return out;
        });
        installMethod(cls, get, "@@:@", ^id(id target, id name) {
            int32_t attr = identify(name);
            if (attr >= 0) return [NSNumber numberWithBool:read(attr) != 0];
            return baseGet ? baseGet(target, get, name) : nil;
        });
        installMethod(cls, set, "v@:@@", ^(id target, id value, id name) {
            int32_t attr = identify(name);
            if (attr >= 0) {
                // nil clears an attribute. Ignore unsupported objects instead of
                // treating a malformed value as a deactivation request.
                if (!value || [value respondsToSelector:@selector(boolValue)]) {
                    write(attr, [value boolValue] ? 1 : 0, rune_app_ax_workspace_active());
                }
                if (!baseSettable || !baseSettable(target, settable, name)) return;
            }
            if (baseSet) baseSet(target, set, value, name);
        });
        objc_setAssociatedObject(cls, &installed, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    // A client may have attached before Rune opened its first window.
    if (baseNames && baseGet) {
        NSArray *existing = baseNames(app, names);
        for (NSString *name in @[enhanced, manual]) {
            if (![existing containsObject:name]) continue;
            id value = baseGet(app, get, name);
            if ([value respondsToSelector:@selector(boolValue)] && [value boolValue]) {
                write(identify(name), 1, rune_app_ax_workspace_active());
            }
        }
    }
}
#endif
#endif
