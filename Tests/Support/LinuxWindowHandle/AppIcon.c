#include "CRuneLinux.h"
#include <SDL2/SDL.h>
#include <SDL2/SDL_syswm.h>
#include <X11/Xatom.h>
#include <stdint.h>
#include <stdio.h>

// A WM can consult _NET_WM_ICON before the first visible map. Verify the
// actual X11 CARDINAL array and ownership after freeing the SDL source.
static uint8_t pixels[256 * 256 * 4];

static bool matches(SDL_SysWMinfo *wm, uint32_t first, uint32_t last) {
    Display *dpy = wm->info.x11.display;
    Atom key = XInternAtom(dpy, "_NET_WM_ICON", False);
    Atom type = None;
    int format = 0;
    unsigned long size = 0, remaining = 0;
    unsigned char *raw = NULL;
    int rc = XGetWindowProperty(dpy, wm->info.x11.window, key, 0, 2 + 256 * 256, False,
                                XA_CARDINAL, &type, &format, &size, &remaining, &raw);
    const unsigned long *data = (const unsigned long *)raw;
    bool ok = rc == Success && type == XA_CARDINAL && format == 32 && size == 2 + 256 * 256 &&
        !remaining && data && data[0] == 256 && data[1] == 256 &&
        (uint32_t)data[2] == first && (uint32_t)data[size - 1] == last;
    if (raw) XFree(raw);
    return ok;
}

static bool probe(bool cpu) {
    RuneLinuxWindowOptions options = {.width = 180, .height = 130};
    RuneLinuxWindow *window = cpu ? rune_linux_open_cpu("Icon", options) : rune_linux_open("Icon", options);
    if (!window) return false;
    SDL_SysWMinfo wm;
    SDL_VERSION(&wm.version);
    bool ok = SDL_GetWindowWMInfo(SDL_GetWindowFromID(rune_linux_id(window)), &wm) &&
        wm.subsystem == SDL_SYSWM_X11;
    if (ok) {
        pixels[0] = 51;
        pixels[1] = 102;
        pixels[2] = 153;
        pixels[3] = 128;
        pixels[sizeof(pixels) - 2] = 255;
        pixels[sizeof(pixels) - 1] = 255;
        rune_linux_set_app_icon(window, pixels);
        pixels[0] = 255;
        ok = matches(&wm, 0x80336699, 0xff0000ff);
        rune_linux_set_app_icon(window, pixels);
        ok = ok && matches(&wm, 0x80ff6699, 0xff0000ff);
    }
    rune_linux_close(window);
    return ok;
}

int main(void) {
    if (!probe(false) || !probe(true)) {
        fprintf(stderr, "Window artwork missing or incorrect (%s)\n", rune_linux_error());
        return 1;
    }
    puts("Window artwork verified before mapping on CPU and GL hosts");
    return 0;
}
