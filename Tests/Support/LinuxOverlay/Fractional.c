/* Run exclusively against a disposable, private headless Sway. */
#include "CRuneLinux.h"
#include <GL/gl.h>
#include <SDL.h>
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

static RuneLinuxOverlay *overlay;
static uint32_t reported;
static int draws;
static int receive(void *unused, const RuneOverlayEvent *event) {
    (void)unused;
    if (event->kind != RuneOverlayDraw) return 0;
    assert(event->width == 180 && event->height == 100);
    reported = rune_overlay_fractional_scale(overlay);
    fprintf(stderr, "draw %d x %d gtk=%d scale120=%u\n", event->width, event->height, event->scale, reported);
    glClearColor(0, 1, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    assert(rune_overlay_present(overlay));
    draws++;
    return 1;
}

static void await_scale(uint32_t requested) {
    int first = draws;
    rune_overlay_redraw(overlay);
    for (int i = 0; i < 1500 && (draws == first || reported != requested); i++) {
        rune_overlay_pump();
        SDL_Delay(3);
    }
    assert(draws > first && reported == requested);
    int width = 0, height = 0;
    assert(rune_overlay_drag_preview(overlay, &width, &height));
    double scale = reported ? reported / 120.0 : rune_overlay_scale(overlay);
    assert(width == (int)(180 * scale + 0.5) && height == (int)(100 * scale + 0.5));
    unsigned char corner[] = {0,0,0,0};
    glReadPixels(width - 1, height - 1, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, corner);
    assert(!corner[0] && corner[1] == 255 && !corner[2] && corner[3] == 255);
}

int main(int argc, char **argv) {
    const char *runtime = getenv("XDG_RUNTIME_DIR"), *display = getenv("WAYLAND_DISPLAY");
    struct stat st;
    if (argc != 3 || strcmp(argv[1], "--private-headless-sway") || !runtime ||
        !display || strncmp(display, "wayland-", 8) || strchr(display, '/') ||
        strcmp(runtime, argv[2]) || stat(runtime, &st) || (st.st_mode & 077) ||
        !getenv("SWAYSOCK") || strncmp(getenv("SWAYSOCK"), runtime, strlen(runtime))) return 2;
    assert(!SDL_Init(SDL_INIT_VIDEO) && !strcmp(SDL_GetCurrentVideoDriver(), "wayland"));
    overlay = rune_overlay_new("Fractional probe", 0, NULL, receive);
    assert(overlay && rune_overlay_backend(overlay) == RuneOverlayLayer);
    RuneOverlayRect bounds;
    rune_overlay_monitor(overlay, 0, 0, NULL, &bounds);
    RuneOverlayLayerGeometry geometry = {.layer = 3, .anchor = 5, .width = 180, .height = 100};
    rune_overlay_place_layer(overlay, &geometry);
    rune_overlay_input(overlay, 1, NULL, 0);
    rune_overlay_show(overlay, 1, 0);
    await_scale(0);
    assert(!system("swaymsg -q 'output * scale 1.25'"));
    await_scale(150);
    assert(!system("swaymsg -q 'output * scale 1.5'"));
    await_scale(180);
    rune_overlay_show(overlay, 0, 0);
    assert(!rune_overlay_fractional_scale(overlay));
    rune_overlay_show(overlay, 1, 0);
    await_scale(180);
    assert(!system("swaymsg -q 'output * scale 1'"));
    await_scale(0);
    rune_overlay_free(overlay);
    rune_overlay_globals_end();
    SDL_Quit();
    puts("Fractional overlay scale passed");
}
