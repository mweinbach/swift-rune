#include "CRuneLinux.h"
#include <SDL2/SDL.h>
#include <SDL2/SDL_syswm.h>
#include <GL/gl.h>
#include <X11/Xutil.h>
#include <stdio.h>

// Check the X server's actual pixels. GL_ALPHA_BITS alone is also 8 when
// SDL's visual discards the alpha component on its way to a depth-24 window.
static bool check(RuneLinuxWindow *window, bool transparent, bool red) {
    if (!rune_linux_make_current(window) || !rune_linux_surface_transparent(window, transparent)) return false;
    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    if (!SDL_GetWindowWMInfo(SDL_GetWindowFromID(rune_linux_id(window)), &info)) return false;
    glClearColor(red, !red, 0, transparent ? 0.5f : 1.0f);
    glClear(GL_COLOR_BUFFER_BIT);
    if (!rune_linux_present(window)) return false;
    glFinish();
    XImage *image = XGetImage(info.info.x11.display, info.info.x11.window, 4, 4, 1, 1, AllPlanes, ZPixmap);
    if (!image) return false;
    unsigned long pixel = XGetPixel(image, 0, 0);
    XDestroyImage(image);
    unsigned long expected = (transparent ? 0x80000000UL : 0xff000000UL) | (red ? 0xff0000 : 0x00ff00);
    if (pixel == expected) return true;
    fprintf(stderr, "X11 pixel %08lx, expected %08lx\n", pixel, expected);
    return false;
}

int main(void) {
    if (!rune_linux_group_begin()) return 1;
    RuneLinuxWindowOptions options = {.width = 120, .height = 80, .visible = true, .borderless = true};
    RuneLinuxWindow *a = rune_linux_open("First", options), *b = rune_linux_open("Second", options);
    if (!a || !b) {
        fprintf(stderr, "Opening X11 windows failed: %s\n", rune_linux_error());
        return 1;
    }
    SDL_SetWindowPosition(SDL_GetWindowFromID(rune_linux_id(a)), 10, 10);
    SDL_SetWindowPosition(SDL_GetWindowFromID(rune_linux_id(b)), 160, 10);
    SDL_PumpEvents();
    bool ok = check(a, true, true) && check(b, false, false) &&
              check(a, false, true) && check(b, true, false);
    rune_linux_close(b);
    ok = ok && check(a, true, true);
    rune_linux_close(a);
    rune_linux_group_end();
    if (!ok) return 1;
    puts("X11 native alpha alternates across two GL contexts: pass");
    return 0;
}
