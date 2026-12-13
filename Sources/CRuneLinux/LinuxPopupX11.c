#if defined(__linux__) && !defined(__ANDROID__)
#include "LinuxPopupInternal.h"
#include "LinuxXkbModifiers.h"
#include <X11/Xatom.h>
#include <X11/XKBlib.h>
#include <X11/Xutil.h>
#include <X11/extensions/shape.h>
#include <xkbcommon/xkbcommon.h>
#include <limits.h>

struct PopupX11Group {
    Display *display;
    Window root, owner;
    RuneLinuxPopup *pointer, *keyboard;
    bool down[256];
    RuneXkbMasks masks;
};

struct PopupX11 {
    Window window;
    Colormap colormap;
    int32_t x, y;
    uint32_t width, height;
    bool wantsGrab;
};

bool popup_x11_connect(RuneLinuxPopupGroup *group, const SDL_SysWMinfo *info) {
    if (!info->info.x11.window || !info->info.x11.display) return false;
    group->x = calloc(1, sizeof *group->x);
    if (!group->x) return false;
    group->x->owner = info->info.x11.window;
    return true;
}

void popup_x11_disconnect(RuneLinuxPopupGroup *group) {
    if (!group->x) return;
    if (group->display) eglTerminate(group->display); // This X connection belongs exclusively to the popup group.
    if (group->x->display) XCloseDisplay(group->x->display);
    free(group->x);
}

// Core X11 events already carry the eight effective real bits. Read
// the server's virtual bindings on connection and keymap changes.
static RuneXkbMasks x11_masks(Display *display) {
    RuneXkbMasks result = rune_xkb_fallback_masks();
    XkbDescPtr map = XkbGetMap(display, XkbVirtualModsMask, XkbUseCoreKbd);
    if (!map) return result;
    if (map->server && XkbGetNames(display, XkbVirtualModNamesMask, map) == Success && map->names) {
        char *names[] = { "Alt", "Super", "Hyper", "Meta", "LevelThree", "ScrollLock" };
        Atom atoms[6];
        int values[6] = {-1, -1, -1, -1, -1, -1};
        if (XInternAtoms(display, names, 6, True, atoms)) {
            for (int i = 0; i < XkbNumVirtualMods; ++i) {
                Atom name = map->names->vmods[i];
                if (name == None) continue;
                for (int n = 0; n < 6; ++n)
                    if (atoms[n] == name) values[n] = map->server->vmods[i];
            }
            result = rune_xkb_resolve_masks(values[0], values[1], values[2], values[3], values[4], values[5],
                                             Mod1Mask, Mod4Mask, Mod5Mask);
        }
    }
    XkbFreeKeyboard(map, XkbAllComponentsMask, True);
    return result;
}

static bool connect_display(RuneLinuxPopupGroup *group) {
    struct PopupX11Group *x = group->x;
    if (x->display) return true;
    SDL_SysWMinfo info;
    if (!popup_info(group, &info)) return false;
    x->display = XOpenDisplay(DisplayString(info.info.x11.display));
    if (!x->display) return false;
    x->root = DefaultRootWindow(x->display);
    x->masks = x11_masks(x->display);
    Bool supported;
    XkbSetDetectableAutoRepeat(x->display, True, &supported);
    return true;
}

bool popup_x11_origin(RuneLinuxPopupGroup *group, RuneLinuxPopup *parent, int32_t *x, int32_t *y) {
    if (!connect_display(group)) return false;
    Window child;
    struct PopupX11Group *host = group->x;
    Window owner = parent ? parent->x->window : host->owner;
    return XTranslateCoordinates(host->display, owner, host->root, 0, 0, x, y, &child) != False;
}

static bool valid(const RuneLinuxPopupPlacement *placement) {
    return placement->pixelWidth && placement->pixelWidth <= UINT16_MAX &&
           placement->pixelHeight && placement->pixelHeight <= UINT16_MAX;
}

static int position(int p) { return SDL_clamp(p, INT16_MIN, INT16_MAX); }

static void configure(RuneLinuxPopup *popup, const RuneLinuxPopupPlacement *placement, uint32_t token) {
    struct PopupX11 *x = popup->x;
    x->x = position(placement->x);
    x->y = position(placement->y);
    x->width = placement->pixelWidth;
    x->height = placement->pixelHeight;
    popup->configuration = (RuneLinuxPopupConfiguration){
        .x = x->x, .y = x->y, .width = placement->width, .height = placement->height,
        .scale = placement->scale, .serial = popup->configuration.serial + 1, .token = token
    };
    popup->configured = true;
}

static void property(Display *display, Window window, const char *name, Atom *values, int count) {
    XChangeProperty(display, window, XInternAtom(display, name, False), XA_ATOM, 32,
                    PropModeReplace, (unsigned char *)values, count);
}

static const long pointer_mask = PointerMotionMask | ButtonPressMask | ButtonReleaseMask |
                                 LeaveWindowMask | EnterWindowMask;

RuneLinuxPopupResult popup_x11_open(RuneLinuxPopup *popup, const RuneLinuxPopupPlacement *placement,
                                    bool grab) {
    RuneLinuxPopupGroup *group = popup->group;
    if (!valid(placement)) return RunePopupBadGeometry;
    if (!connect_display(group)) return RunePopupNoBackend;
    Display *display = group->x->display;
    if (!popup_egl(group, EGL_PLATFORM_X11_KHR, display)) return RunePopupNoRenderer;
    struct PopupX11 *x = calloc(1, sizeof *x);
    if (!x) return RunePopupBackendFailed;
    popup->x = x;
    configure(popup, placement, 0);
    EGLint visualID;
    if (!eglGetConfigAttrib(group->display, group->config, EGL_NATIVE_VISUAL_ID, &visualID))
        return RunePopupNoRenderer;
    int count;
    XVisualInfo target = { .visualid = (VisualID)visualID };
    XVisualInfo *visual = XGetVisualInfo(display, VisualIDMask, &target, &count);
    if (!visual) return RunePopupNoRenderer;
    x->colormap = XCreateColormap(display, group->x->root, visual->visual, AllocNone);
    XSetWindowAttributes attributes = {
        .override_redirect = True, .colormap = x->colormap, .border_pixel = 0, .background_pixel = 0,
        .event_mask = StructureNotifyMask | ExposureMask |
                      (popup->passive ? 0 : (pointer_mask | KeyPressMask | KeyReleaseMask | FocusChangeMask))
    };
    x->window = XCreateWindow(display, group->x->root, x->x, x->y, x->width, x->height, 0, visual->depth,
                              InputOutput, visual->visual, CWOverrideRedirect | CWColormap | CWBorderPixel |
                              CWBackPixel | CWEventMask, &attributes);
    XFree(visual);
    if (!x->window) return RunePopupSurfaceFailed;
    XSetTransientForHint(display, x->window, popup->parent ? popup->parent->x->window : group->x->owner);
    XWMHints hints = { .flags = InputHint, .input = False };
    XSetWMHints(display, x->window, &hints);
    Atom type = XInternAtom(display, popup->passive ? "_NET_WM_WINDOW_TYPE_TOOLTIP"
                                                   : "_NET_WM_WINDOW_TYPE_POPUP_MENU", False);
    property(display, x->window, "_NET_WM_WINDOW_TYPE", &type, 1);
    Atom state[] = { XInternAtom(display, "_NET_WM_STATE_SKIP_TASKBAR", False),
                     XInternAtom(display, "_NET_WM_STATE_SKIP_PAGER", False) };
    property(display, x->window, "_NET_WM_STATE", state, 2);
    if (popup->passive) {
        int eventBase, errorBase, major, minor;
        if (!XShapeQueryExtension(display, &eventBase, &errorBase) ||
            !XShapeQueryVersion(display, &major, &minor) || (major == 1 && minor < 1)) return RunePopupNoProtocol;
        XShapeCombineRectangles(display, x->window, ShapeInput, 0, 0, NULL, 0, ShapeSet, Unsorted);
    }
    x->wantsGrab = grab && !popup->passive;
    XFlush(display);
    if (!popup_drawable(popup, x->window)) return RunePopupNoRenderer;
    popup_watch(group, ConnectionNumber(display));
    return RunePopupOK;
}

RuneLinuxPopupResult popup_x11_move(RuneLinuxPopup *popup, const RuneLinuxPopupPlacement *placement,
                                    uint32_t token) {
    if (!valid(placement)) return RunePopupBadGeometry;
    configure(popup, placement, token);
    struct PopupX11 *x = popup->x;
    Display *display = popup->group->x->display;
    XMoveResizeWindow(display, x->window, x->x, x->y, x->width, x->height);
    XFlush(display);
    return RunePopupOK;
}

static void grab_input(RuneLinuxPopup *popup) {
    struct PopupX11Group *host = popup->group->x;
    Display *display = host->display;
    bool pointer = XGrabPointer(display, popup->x->window, True, pointer_mask, GrabModeAsync,
                                GrabModeAsync, None, None, CurrentTime) == GrabSuccess;
    bool keyboard = XGrabKeyboard(display, popup->x->window, False, GrabModeAsync,
                                  GrabModeAsync, CurrentTime) == GrabSuccess;
    if (pointer) host->pointer = popup;
    if (keyboard) host->keyboard = popup;
    popup->grabbed = pointer || keyboard;
}

bool popup_x11_map(RuneLinuxPopup *popup) {
    Display *display = popup->group->x->display;
    XMapRaised(display, popup->x->window);
    if (popup->x->wantsGrab) grab_input(popup);
    XFlush(display);
    return true;
}

bool popup_x11_keyboard(const RuneLinuxPopupGroup *group) {
    return group->x && group->x->keyboard;
}

void popup_x11_close(RuneLinuxPopup *popup) {
    if (!popup->x) return;
    struct PopupX11Group *host = popup->group->x;
    Display *display = host->display;
    if (host->pointer == popup) {
        XUngrabPointer(display, CurrentTime);
        host->pointer = NULL;
    }
    if (host->keyboard == popup) {
        XUngrabKeyboard(display, CurrentTime);
        host->keyboard = NULL;
        memset(host->down, 0, sizeof host->down);
    }
    if (popup->x->window) XDestroyWindow(display, popup->x->window);
    if (popup->x->colormap) XFreeColormap(display, popup->x->colormap);
    free(popup->x);
    if (popup->grabbed) {
        for (RuneLinuxPopup *p = popup->group->first; p; p = p->next) {
            if (p->mapped && p->x->wantsGrab && !p->done) { grab_input(p); break; }
        }
    }
    XFlush(display);
}

static unsigned mods(const struct PopupX11Group *host, unsigned state) {
    return rune_xkb_virtual_bits(host->masks, state) |
           ((state & ShiftMask) ? RuneLinuxShift : 0) |
           ((state & ControlMask) ? RuneLinuxControl : 0) |
           ((state & LockMask) ? RuneLinuxCapsLock : 0) |
           ((state & Mod2Mask) ? RuneLinuxNumLock : 0);
}

static void key(RuneLinuxPopup *popup, XKeyEvent *event, bool pressed) {
    struct PopupX11Group *host = popup->group->x;
    unsigned code = event->keycode & 255;
    bool repeat = pressed && host->down[code];
    host->down[code] = pressed;
    unsigned modifiers = mods(popup->group->x, event->state);
    KeySym symbol = NoSymbol;
    unsigned consumed;
    XkbLookupKeySym(host->display, code, event->state, &consumed, &symbol);
    popup_key(popup, (uint32_t)symbol, code - 8, modifiers, pressed, repeat);
    char text[16];
    if (pressed && xkb_keysym_to_utf8((uint32_t)symbol, text, sizeof text) > 1)
        popup_text(popup, text, modifiers, repeat);
}

static void button(RuneLinuxPopup *popup, XButtonEvent *event, bool pressed) {
    unsigned b = event->button;
    bool inside = event->x >= 0 && event->y >= 0 &&
                  (unsigned)event->x < popup->x->width && (unsigned)event->y < popup->x->height;
    if (!inside && pressed && popup->group->x->pointer == popup) {
        popup_enqueue(popup, (RuneLinuxEvent){ .kind = RuneLinuxButton, .code = 0, .active = true });
        return;
    }
    float scale = popup->configuration.scale;
    RuneLinuxEvent input = { .kind = RuneLinuxButton, .active = pressed, .modifiers = mods(popup->group->x, event->state),
                             .x = event->x / scale, .y = event->y / scale };
    if (b >= 4 && b <= 7) {
        if (!pressed) return;
        input.kind = RuneLinuxWheel;
        input.active = false;
        input.dy = (b == 4) - (b == 5);
        input.dx = (b == 7) - (b == 6);
    } else if (b <= 3) input.code = (int)b;
    else if (b == 8 || b == 9) input.code = (int)b - 4;
    else return;
    popup_enqueue(popup, input);
}

void popup_x11_pump(RuneLinuxPopupGroup *group) {
    Display *display = group->x->display;
    if (!display) return;
    for (int i = 0; i < 1024 && XPending(display); ++i) {
        XEvent event;
        XNextEvent(display, &event);
        if (event.type == MappingNotify) {
            XRefreshKeyboardMapping(&event.xmapping);
            if (event.xmapping.request != MappingPointer)
                group->x->masks = x11_masks(display);
            continue;
        }
        RuneLinuxPopup *popup = group->first;
        while (popup && (!popup->x || popup->x->window != event.xany.window)) popup = popup->next;
        if (!popup) continue;
        float scale = popup->configuration.scale;
        switch (event.type) {
        case Expose:
            if (!event.xexpose.count) popup_enqueue(popup, (RuneLinuxEvent){ .kind = RuneLinuxExposed });
            break;
        case FocusOut: {
            // The server reports focus transitions when grabs begin/end and
            // when crossing child or pointer-root boundaries. None indicates
            // the user leaving the popup stack.
            const XFocusChangeEvent *focus = &event.xfocus;
            if ((focus->mode == NotifyNormal || focus->mode == NotifyWhileGrabbed) &&
                focus->detail != NotifyInferior && focus->detail != NotifyPointer &&
                focus->detail != NotifyPointerRoot && focus->detail != NotifyDetailNone)
                popup->done = true;
            break;
        }
        case UnmapNotify: popup->done = true; break;
        case DestroyNotify: popup->done = true; popup->x->window = None; break;
        case MotionNotify:
            popup_enqueue(popup, (RuneLinuxEvent){ .kind = RuneLinuxMotion, .x = event.xmotion.x / scale,
                         .y = event.xmotion.y / scale, .modifiers = mods(group->x, event.xmotion.state) });
            break;
        case EnterNotify:
            popup_enqueue(popup, (RuneLinuxEvent){ .kind = RuneLinuxMotion, .x = event.xcrossing.x / scale,
                         .y = event.xcrossing.y / scale, .modifiers = mods(group->x, event.xcrossing.state) });
            break;
        case LeaveNotify: popup_enqueue(popup, (RuneLinuxEvent){ .kind = RuneLinuxLeave }); break;
        case KeyPress: case KeyRelease: key(popup, &event.xkey, event.type == KeyPress); break;
        case ButtonPress: case ButtonRelease: button(popup, &event.xbutton, event.type == ButtonPress); break;
        default: break;
        }
    }
    if (XPending(display)) rune_linux_wake(group->id, group->wake);
}
#endif
