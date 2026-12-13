#if defined(__linux__) && !defined(__ANDROID__)
#include "X11ResizeSync.h"
#include <SDL2/SDL_syswm.h>
#include <stdlib.h>
#ifdef SDL_VIDEO_DRIVER_X11
#include <X11/Xatom.h>
#include <X11/extensions/sync.h>

struct RuneX11ResizeSync {
    Display *display;
    Window xid;
    XSyncCounter counter;
    Atom protocols, request;
    uint32_t window_id;
    RuneX11ResizeSync *next;
    Atom wm_changed[4];
};

// SDL and all X11 operations below run on the video thread. Preserve an
// embedding application's event subscription when the last window closes.
static RuneX11ResizeSync *active;
static Uint8 prior_events;

RuneX11ResizeSync *rune_x11_resize_open(SDL_Window *window) {
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!SDL_GetWindowWMInfo(window, &info) || info.subsystem != SDL_SYSWM_X11) return NULL;
    Display *display = info.info.x11.display;
    Window xid = info.info.x11.window;
    int major, minor;
    if (!XSyncQueryExtension(display, &major, &minor) ||
        !XSyncInitialize(display, &major, &minor) || major < 3) return NULL;

    Atom protocols = XInternAtom(display, "WM_PROTOCOLS", False);
    Atom request = XInternAtom(display, "_NET_WM_SYNC_REQUEST", False);
    Atom property = XInternAtom(display, "_NET_WM_SYNC_REQUEST_COUNTER", False);
    Atom *existing = NULL;
    int count = 0;
    if (!XGetWMProtocols(display, xid, &existing, &count)) return NULL;
    for (int i = 0; i < count; ++i) {
        // Defer to SDL if its backend has its own synchronized-resize support.
        if (existing[i] == request) { XFree(existing); return NULL; }
    }
    XFree(existing);
    RuneX11ResizeSync *state = calloc(1, sizeof *state);
    if (!state) return NULL;
    XSyncValue zero;
    XSyncIntToValue(&zero, 0);
    XSyncCounter counter = XSyncCreateCounter(display, zero);
    if (!counter) { free(state); return NULL; }
    *state = (RuneX11ResizeSync) {
        display, xid, counter, protocols, request, SDL_GetWindowID(window), active, {0}
    };
    // Reuse SDL's native event subscription for frame/action changes that
    // don't resize or move the window. Ignore unrelated property traffic.
    char *names[] = {"_NET_WM_ALLOWED_ACTIONS", "_GTK_EDGE_CONSTRAINTS", "_NET_FRAME_EXTENTS", "_NET_WM_STATE"};
    XInternAtoms(display, names, SDL_arraysize(names), False, state->wm_changed);
    XWindowAttributes attributes;
    if (XGetWindowAttributes(display, xid, &attributes) && !(attributes.your_event_mask & PropertyChangeMask))
        XSelectInput(display, xid, attributes.your_event_mask | PropertyChangeMask);
    if (!active) prior_events = SDL_EventState(SDL_SYSWMEVENT, SDL_ENABLE);
    active = state;

    // Xlib encodes 32-bit properties from native longs even on LP64.
    XChangeProperty(display, xid, property, XA_CARDINAL, 32, PropModeReplace,
                    (unsigned char *)&counter, 1);
    XChangeProperty(display, xid, protocols, XA_ATOM, 32, PropModeAppend,
                    (unsigned char *)&request, 1);
    return state;
}

RuneLinuxEventKind rune_x11_resize_message(const SDL_SysWMmsg *msg, RuneLinuxEvent *out) {
    if (!msg || msg->subsystem != SDL_SYSWM_X11) return RuneLinuxIgnored;
    const XEvent *x = &msg->msg.x11.event;
    if (x->type != ConfigureNotify && x->type != ClientMessage && x->type != PropertyNotify)
        return RuneLinuxIgnored;
    Window xid = x->type == ConfigureNotify ? x->xconfigure.window : x->xany.window;
    for (const RuneX11ResizeSync *state = active; state; state = state->next) {
        if (state->xid != xid || state->display != x->xany.display) continue;
        if (x->type == PropertyNotify) {
            for (size_t i = 0; i < SDL_arraysize(state->wm_changed); ++i) {
                if (!state->wm_changed[i] || x->xproperty.atom != state->wm_changed[i]) continue;
                out->windowID = state->window_id;
                return RuneLinuxChromeChanged;
            }
            break;
        }
        if (x->type == ConfigureNotify) {
            out->windowID = state->window_id;
            return RuneLinuxSyncConfigure;
        }
        if (x->xclient.message_type != state->protocols || x->xclient.format != 32 ||
            (uint32_t)x->xclient.data.l[0] != (uint32_t)state->request) break;
        out->windowID = state->window_id;
        out->resize.messageType = x->xclient.message_type;
        out->resize.wmProtocols = state->protocols;
        out->resize.syncRequest = state->request;
        out->resize.format = x->xclient.format;
        for (int i = 0; i < 5; ++i) out->resize.data[i] = x->xclient.data.l[i];
        return RuneLinuxSyncRequest;
    }
    return RuneLinuxIgnored;
}

void rune_x11_resize_ack(RuneX11ResizeSync *state, int32_t hi, uint32_t lo) {
    if (!state || (!hi && !lo)) return;
    XSyncValue value;
    XSyncIntsToValue(&value, lo, hi);
    XSyncSetCounter(state->display, state->counter, value);
    // Do not wait for SDL's next input pump to release the compositor.
    XFlush(state->display);
}

void rune_x11_resize_close(RuneX11ResizeSync *state) {
    if (!state) return;
    for (RuneX11ResizeSync **p = &active; *p; p = &(*p)->next) {
        if (*p == state) { *p = state->next; break; }
    }
    if (!active) SDL_EventState(SDL_SYSWMEVENT, prior_events);
    XSyncDestroyCounter(state->display, state->counter);
    free(state);
}
#else
RuneX11ResizeSync *rune_x11_resize_open(SDL_Window *window) { return NULL; }
void rune_x11_resize_close(RuneX11ResizeSync *state) {}
RuneLinuxEventKind rune_x11_resize_message(const SDL_SysWMmsg *msg, RuneLinuxEvent *out) {
    return RuneLinuxIgnored;
}
void rune_x11_resize_ack(RuneX11ResizeSync *state, int32_t hi, uint32_t lo) {}
#endif
#endif
