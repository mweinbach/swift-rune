#ifndef RUNE_GPU_LINUX_DRI3_H
#define RUNE_GPU_LINUX_DRI3_H

#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

/* A DRI3 Open reply transfers ownership of every descriptor. Even malformed
 * responses must not retain an FD in the process. Use the device number
 * only for a single character device, as for Wayland main_device. */
static int rune_dri3_consume(unsigned version, unsigned count, const int *fds, uint64_t *device) {
    struct stat st;
    if (!fds) return 0;
    int valid = device && version >= 1 && count == 1 && !fstat(fds[0], &st) && S_ISCHR(st.st_mode);
    if (valid) *device = (uint64_t)st.st_rdev;
    for (unsigned i = 0; i < count; ++i) if (fds[i] >= 0) close(fds[i]);
    return valid;
}

/* This optional probe has no X11 or xcb-dri3 linker dependency. Keep the
 * small public XCB wire layouts local so a Wayland-only toolchain can still
 * build Rune on installations without the DRI3 development package. */
typedef struct { unsigned sequence; } RuneDRI3Cookie;
typedef struct { void *data; int remaining, index; } RuneXcbRoots;
typedef struct {
    uint8_t response_type, detail;
    uint16_t sequence;
    uint32_t length, major_version, minor_version;
    uint8_t pad[16];
} RuneDRI3Version;
typedef struct {
    uint8_t response_type, nfd;
    uint16_t sequence;
    uint32_t length;
    uint8_t pad[24];
} RuneDRI3Open;
_Static_assert(sizeof(RuneDRI3Open) == 32 && sizeof(RuneDRI3Version) == 32, "DRI3 reply layout");

static int rune_dri3_probe(void *xcb, void *dri3, uint64_t *device) {
    void *(*connect)(const char *, int *);
    int (*connection_has_error)(void *);
    void (*disconnect)(void *);
    const void *(*get_setup)(void *);
    RuneXcbRoots (*setup_roots_iterator)(const void *);
    void (*screen_next)(RuneXcbRoots *);
    RuneDRI3Cookie (*dri3_query_version)(void *, uint32_t, uint32_t);
    RuneDRI3Version *(*dri3_query_version_reply)(void *, RuneDRI3Cookie, void **);
    RuneDRI3Cookie (*dri3_open)(void *, uint32_t, uint32_t);
    RuneDRI3Open *(*dri3_open_reply)(void *, RuneDRI3Cookie, void **);
    int *(*dri3_open_reply_fds)(void *, RuneDRI3Open *);
#define LOAD_XCB(lib, fn) do { \
        void *symbol = dlsym(lib, "xcb_" #fn); \
        if (!symbol) return 0; \
        _Static_assert(sizeof(fn) == sizeof(symbol), "XCB function pointer size"); \
        memcpy(&fn, &symbol, sizeof(fn)); \
    } while (0)
    LOAD_XCB(xcb, connect);
    LOAD_XCB(xcb, connection_has_error);
    LOAD_XCB(xcb, disconnect);
    LOAD_XCB(xcb, get_setup);
    LOAD_XCB(xcb, setup_roots_iterator);
    LOAD_XCB(xcb, screen_next);
    LOAD_XCB(dri3, dri3_query_version);
    LOAD_XCB(dri3, dri3_query_version_reply);
    LOAD_XCB(dri3, dri3_open);
    LOAD_XCB(dri3, dri3_open_reply);
    LOAD_XCB(dri3, dri3_open_reply_fds);
#undef LOAD_XCB

    int screen = 0, valid = 0;
    void *connection = connect(NULL, &screen);
    if (!connection) return 0;
    if (screen < 0 || connection_has_error(connection)) goto finish;
    const void *setup = get_setup(connection);
    if (!setup) goto finish;
    RuneXcbRoots roots = setup_roots_iterator(setup);
    while (screen-- > 0 && roots.remaining > 0) screen_next(&roots);
    if (!roots.data || roots.remaining < 1) goto finish;
    uint32_t root;
    memcpy(&root, roots.data, sizeof(root)); /* first xcb_screen_t field */
    RuneDRI3Cookie query = dri3_query_version(connection, 1, 0);
    RuneDRI3Version *version = dri3_query_version_reply(connection, query, NULL);
    if (!version) goto finish;
    unsigned major = version->major_version;
    free(version);
    if (major < 1) goto finish;
    RuneDRI3Cookie open = dri3_open(connection, root, 0);
    RuneDRI3Open *reply = dri3_open_reply(connection, open, NULL);
    if (reply) {
        valid = rune_dri3_consume(major, reply->nfd, dri3_open_reply_fds(connection, reply), device);
        free(reply);
    }
finish:
    disconnect(connection);
    return valid;
}

static int rune_x11_probe_device(uint64_t *device) {
    void *xcb = dlopen("libxcb.so.1", RTLD_NOW | RTLD_LOCAL);
    if (!xcb) return 0;
    void *dri3 = dlopen("libxcb-dri3.so.0", RTLD_NOW | RTLD_LOCAL);
    int valid = dri3 && rune_dri3_probe(xcb, dri3, device);
    if (dri3) dlclose(dri3);
    dlclose(xcb);
    return valid;
}

#endif
