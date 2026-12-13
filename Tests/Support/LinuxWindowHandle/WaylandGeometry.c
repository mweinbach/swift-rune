// Verify that the Wayland geometry watcher follows SDL's real, mapped
// drawable on both sides of a role recreation. Run only on a private display.
#include "../../../Sources/CRuneLinux/WaylandGeometry.c"
#include <poll.h>
#include <GL/gl.h>
#include <SDL2/SDL.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "Line %d: %s (%s)\n", __LINE__, #condition, SDL_GetError()); \
        exit(EXIT_FAILURE); \
    } \
} while (0)

static void pump(unsigned ms) {
    Uint32 start = SDL_GetTicks();
    do {
        SDL_PumpEvents();
        SDL_Delay(2);
    } while (SDL_GetTicks() - start < ms);
}

static bool observed(RuneWaylandGeometry *watch, int state) {
    Uint32 start = SDL_GetTicks();
    while (SDL_GetTicks() - start < 1500) {
        pump(5);
        if (rune_linux_geometry_has_output(watch) == state) return true;
    }
    return false;
}

static void submit(RuneLinuxWindow *host, bool cpu) {
    int w, h, px, py;
    rune_linux_size(host, &w, &h, &px, &py);
    CHECK(w > 0 && h > 0 && px > 0 && py > 0);
    if (cpu) {
        uint8_t *pixels = calloc((size_t)px * py, 4);
        CHECK(pixels);
        memset(pixels, 255, (size_t)px * py * 4);
        const uint32_t rect[4] = {0, 0, (uint32_t)px, (uint32_t)py};
        CHECK(rune_linux_cpu_present(host, pixels, px, py, px * 4, rect, 1, true) == 1);
        free(pixels);
    } else {
        glClearColor(0.25f, 0.75f, 0.1f, 1.0f);
        glClear(GL_COLOR_BUFFER_BIT);
        CHECK(rune_linux_present(host));
    }
}

static void exercise(bool cpu) {
    RuneLinuxWindowOptions opts = {.width = 120, .height = 80, .visible = false, .borderless = true};
    RuneLinuxWindow *host = cpu ? rune_linux_open_cpu("Geometry CPU", opts) : rune_linux_open("Geometry GL", opts);
    CHECK(host);
    if (!rune_linux_is_wayland()) {
        CHECK(!rune_linux_geometry_watch(host));
        rune_linux_close(host);
        return;
    }
    // Closing immediately must unregister both pending callbacks.
    rune_linux_geometry_close(rune_linux_geometry_watch(host));
    RuneWaylandGeometry *watch = rune_linux_geometry_watch(host);
    CHECK(watch);
    pump(35);
    CHECK(!rune_linux_is_shown(host));
    CHECK(rune_linux_geometry_has_output(watch) == 0);
    CHECK(!rune_linux_geometry_changed(watch));
    for (int i = 0; i < 2; ++i) {
        rune_linux_show(host);
        submit(host, cpu);
        CHECK(observed(watch, 1));
        CHECK(rune_linux_geometry_changed(watch));
        CHECK(!rune_linux_geometry_changed(watch));
        pump(30);
        CHECK(rune_linux_geometry_has_output(watch) == 1);
        CHECK(!rune_linux_geometry_changed(watch));
        CHECK(rune_linux_drag_target_visible(host));
        rune_linux_hide(host);
        CHECK(observed(watch, 0));
        CHECK(rune_linux_geometry_changed(watch));
        CHECK(!rune_linux_geometry_changed(watch));
    }
    rune_linux_geometry_close(watch);
    pump(10);
    rune_linux_close(host);
}

// The companion Sway case controls two nested outputs over a private IPC socket.
static int controlled(void) {
    RuneLinuxWindowOptions opts = {.width = 120, .height = 80, .visible = false,
                                   .resizable = true, .borderless = true};
    RuneLinuxWindow *host = rune_linux_open("Rune geometry probe", opts);
    CHECK(host && rune_linux_is_wayland());
    rune_linux_show(host);
    submit(host, false);
    RuneWaylandGeometry *watch = rune_linux_geometry_watch(host);
    CHECK(watch);
    for (;;) {
        pump(5);
        struct pollfd fd = {.fd = STDIN_FILENO, .events = POLLIN};
        if (poll(&fd, 1, 0) <= 0) continue;
        char op;
        if (read(STDIN_FILENO, &op, 1) != 1 || op == 'q') break;
        if (op == 'd') {
            // Duplicate announcement must not replace an entered output.
            for (struct Output *o = watch->outputs; o; o = o->next)
                global(watch, watch->registry, o->name, "wl_output", 3);
        } else if (op == 'r') {
            // A compositor can destroy a monitor without a final surface.leave.
            for (struct Output *o = watch->outputs; o; o = o->next) {
                if (o->entered) {
                    removed(watch, watch->registry, o->name);
                    break;
                }
            }
        }
        int active = 0, total = 0;
        for (struct Output *o = watch->outputs; o; o = o->next) {
            ++total;
            if (o->entered) ++active;
        }
        printf("%d %d %d %d\n", total, active, rune_linux_geometry_has_output(watch),
               rune_linux_geometry_changed(watch));
        fflush(stdout);
    }
    rune_linux_geometry_close(watch);
    rune_linux_close(host);
    return 0;
}

int main(void) {
    if (getenv("RUNE_TEST_GEOMETRY_IPC")) return controlled();
    exercise(false);
    exercise(true);
    puts("Wayland geometry membership passed");
    return 0;
}
