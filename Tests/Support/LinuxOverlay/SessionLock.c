/* Run exclusively via session-lock.sh, on its private headless compositor. */
#include "CRuneLinux.h"
#include <GL/gl.h>
#include <SDL.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #test); abort(); } } while (0)

typedef struct {
    RuneLinuxOverlay *overlay;
    RuneSessionSurface *role;
    uint32_t output;
    RuneSessionConfigure size;
    int pending, drawn;
} Panel;

static int event(void *data, const RuneOverlayEvent *ev) {
    Panel *p = data;
    if (ev->kind == RuneOverlayDraw) {
        CHECK(p->role && ev->width == (int)p->size.width && ev->height == (int)p->size.height);
        if (p->pending) {
            CHECK(rune_session_surface_ack(p->role, p->size.serial));
            CHECK(!rune_session_surface_ack(p->role, p->size.serial));
            p->pending = 0;
        }
        glClearColor(.1f, .2f, .3f, 1);
        glClear(GL_COLOR_BUFFER_BIT);
        ++p->drawn;
    } else if (ev->kind == RuneOverlayUnmapping) {
        CHECK(p->role);
        rune_session_surface_destroy(p->role, 0);
        p->role = NULL;
    }
    return 1;
}

static void show(RuneSessionLock *s, uint64_t id, Panel *p, int index) {
    p->overlay = rune_overlay_new_lock("Private Rune lock probe", p, event);
    CHECK(p->overlay && rune_overlay_backend(p->overlay) == RuneOverlayLock);
    RuneOverlayRect bounds = {0};
    rune_overlay_monitor(p->overlay, index, 0, NULL, &bounds);
    CHECK(bounds.width > 0 && bounds.height > 0);
    void *output = rune_overlay_lock_output(p->overlay);
    void *surface = rune_overlay_lock_surface(p->overlay);
    p->output = rune_session_output_id(output);
    CHECK(p->output && surface);
    CHECK(!rune_session_surface_new(s, id + 1, surface, output));
    p->role = rune_session_surface_new(s, id, surface, output);
    CHECK(p->role);
    CHECK(!rune_overlay_lock_size(p->overlay, 0, 10));
    rune_overlay_show(p->overlay, 1, 0);
    CHECK(!rune_overlay_wayland_surface(p->overlay)); /* no map before configure */
    CHECK(rune_overlay_make_current(p->overlay));
}

static void step(RuneSessionLock *s, Panel *panels) {
    rune_overlay_lock_pump();
    CHECK(rune_session_lock_dispatch(s));
    for (int i = 0; i < 2; i++) {
        Panel *p = panels + i;
        RuneSessionConfigure c;
        if (!p->role || !rune_session_surface_configure(p->role, &c) ||
            (p->pending && p->size.serial == c.serial)) continue;
        CHECK(c.width && c.height && !rune_session_surface_ack(p->role, c.serial + 1));
        p->pending = 1;
        p->size = c;
        CHECK(rune_overlay_lock_size(p->overlay, c.width, c.height));
        rune_overlay_show(p->overlay, 1, 0);
        CHECK(rune_overlay_wayland_surface(p->overlay));
    }
    CHECK(rune_session_lock_flush(s) >= 0);
    usleep(3000);
}

static void probe(RuneSessionLock *s, uint64_t id, int resize) {
    CHECK(rune_session_lock_supported(s));
    rune_session_lock_request(s, id);
    Panel panels[2] = {0};
    show(s, id, panels, 0);
    show(s, id, panels + 1, 1);
    CHECK(panels[0].output != panels[1].output);
    RuneSessionEvent next;
    int locked = 0;
    for (int i = 0; i < 800 && (!locked || !panels[0].drawn || !panels[1].drawn); i++) {
        step(s, panels);
        while (rune_session_lock_next(s, &next)) {
            CHECK(!locked && next.lock_id == id && next.kind == RuneSessionLocked);
            locked = 1;
        }
    }
    CHECK(locked && panels[0].drawn && panels[1].drawn);
    if (resize) {
        /* Exercise a new configure while both output surfaces have buffers. */
        CHECK(system("swaymsg -q 'output * resolution 1024x768'") == 0);
        for (int i = 0; i < 800; ++i) {
            step(s, panels);
            if (panels[0].size.width == 1024 && panels[1].size.width == 1024 &&
                !panels[0].pending && !panels[1].pending) break;
        }
        CHECK(panels[0].size.width == 1024 && panels[1].size.width == 1024);
        CHECK(!panels[0].pending && !panels[1].pending);
    }
    rune_overlay_show(panels[0].overlay, 0, 0);
    CHECK(!panels[0].role); /* lock role released before GTK null-buffer commit */
    rune_overlay_free(panels[0].overlay);
    rune_session_lock_destroy(s, id, 1);
    rune_session_lock_sync(s, id);
    rune_session_surface_destroy(panels[1].role, 0);
    rune_overlay_free(panels[1].overlay);
    int acknowledged = 0;
    for (int i = 0; i < 50 && !acknowledged; ++i) {
        CHECK(rune_session_lock_dispatch(s));
        if (rune_session_lock_next(s, &next)) {
            CHECK(next.lock_id == id && next.kind == RuneSessionUnlocked);
            acknowledged = 1;
            break;
        }
        int status = rune_session_lock_flush(s);
        CHECK(status >= 0 && rune_session_lock_read(s, 100, status > 0) != RuneLockError);
    }
    CHECK(acknowledged && !rune_session_lock_pending(s) && !rune_session_lock_failed(s));
    printf("lock %llu: two outputs, %d + %d frames, explicit unlock acknowledged\n",
           (unsigned long long)id, panels[0].drawn, panels[1].drawn);
}

int main(int argc, char **argv) {
    const char *runtime = getenv("XDG_RUNTIME_DIR"), *display = getenv("WAYLAND_DISPLAY");
    struct stat st;
    if (argc != 3 || strcmp(argv[1], "--private-headless-sway") || !runtime ||
        !getenv("WLR_BACKENDS") || strcmp(getenv("WLR_BACKENDS"), "headless") ||
        !display || strchr(display, '/') || getenv("WAYLAND_SOCKET") || getenv("DISPLAY") ||
        strcmp(runtime, argv[2]) || stat(runtime, &st) || (st.st_mode & 077) ||
        !getenv("SWAYSOCK") || strncmp(getenv("SWAYSOCK"), runtime, strlen(runtime))) return 2;
    CHECK(SDL_Init(SDL_INIT_VIDEO) == 0);
    RuneSessionLock *s = rune_session_lock_open(rune_overlay_lock_display());
    CHECK(s);
    probe(s, 83, 1);
    probe(s, 84, 0);
    rune_session_lock_close(s);
    SDL_Quit();
    return 0;
}
