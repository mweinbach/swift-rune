// platform/cpu_frames/x11/{upload,shm}.rs
#if defined(__linux__) && !defined(__ANDROID__)
#include "X11CPUUpload.h"
#include <X11/Xutil.h>
#include <xcb/shm.h>
#include <sys/shm.h>
#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>

// Coordinates are half-open. Merge nearby damage but avoid a full-width
// upload for distant blinking carets or two thin overlapping bars.
enum { max_input = 64, max_rects = 16, merge_cost = 4096, page = 4096, shrink_floor = 4 * 1024 * 1024,
       max_segment = 256 * 1024 * 1024 };
typedef struct { uint32_t x0, y0, x1, y1; } Rect;

static uint32_t smaller(uint32_t a, uint32_t b) { return a < b ? a : b; }
static uint32_t larger(uint32_t a, uint32_t b) { return a > b ? a : b; }

static Rect bounds(Rect a, Rect b) {
    return (Rect){smaller(a.x0, b.x0), smaller(a.y0, b.y0), larger(a.x1, b.x1), larger(a.y1, b.y1)};
}

static uint64_t area(Rect r) {
    if (r.x0 >= r.x1 || r.y0 >= r.y1) return 0;
    return (uint64_t)(r.x1 - r.x0) * (r.y1 - r.y0);
}

static uint64_t waste(Rect a, Rect b) {
    Rect intersection = { larger(a.x0, b.x0), larger(a.y0, b.y0), smaller(a.x1, b.x1), smaller(a.y1, b.y1) };
    return area(bounds(a, b)) - (area(a) + area(b) - area(intersection));
}

static int compare_rects(const void *left, const void *right) {
    const Rect *a = left, *b = right;
    if (a->y0 != b->y0) return a->y0 < b->y0 ? -1 : 1;
    if (a->x0 != b->x0) return a->x0 < b->x0 ? -1 : 1;
    if (a->y1 != b->y1) return a->y1 < b->y1 ? -1 : 1;
    return (a->x1 > b->x1) - (a->x1 < b->x1);
}

static unsigned plan_rects(const uint32_t *rects, uint32_t count, uint32_t width, uint32_t height,
                           Rect out[max_input]) {
    unsigned n = 0;
    Rect box = {width, height, 0, 0};
    for (uint32_t i = 0; i < count; ++i, rects += 4) {
        Rect r = {rects[0], rects[1], smaller(rects[2], width), smaller(rects[3], height)};
        if (!area(r)) continue;
        box = bounds(box, r);
        if (n < max_input) out[n] = r;
        ++n;
    }
    if (n < 2) return n;
    if (n > max_input) { out[0] = box; return 1; }
    while (n > 1) {
        uint64_t best = UINT64_MAX;
        unsigned a = 0, b = 1;
        for (unsigned i = 0; i + 1 < n; ++i) {
            for (unsigned j = i + 1; j < n; ++j) {
                uint64_t cost = waste(out[i], out[j]);
                if (cost < best) { best = cost; a = i; b = j; }
            }
        }
        if (n <= max_rects && best > merge_cost) break;
        out[a] = bounds(out[a], out[b]);
        out[b] = out[--n];
    }
    if (n > 1) {
        uint64_t total = 0;
        for (unsigned i = 0; i < n; ++i) total += area(out[i]);
        if (4 * total >= 3 * area(box) || area(box) <= total + merge_cost * (n - 1)) {
            out[0] = box;
            return 1;
        }
        qsort(out, n, sizeof *out, compare_rects);
    }
    return n;
}

// Only this surface's private connection receives MIT-SHM completions
// and errors. This avoids process-wide Xlib error handlers, and keeps
// SDL's window, input and expose events on the original Display.
struct RuneX11Upload {
    Display *display;
    Window window;
    Visual *visual;
    unsigned depth;
    GC gc;

    xcb_connection_t *conn;
    xcb_gcontext_t shm_gc;
    uint8_t completion, bad_seg;
    xcb_shm_seg_t segment;
    uint8_t *bytes;
    size_t capacity;
    uint16_t first_seq, last_seq;
    bool pending, repaint;
};

static size_t allocation_size(size_t capacity, size_t needed) {
    if (!needed || needed > max_segment) return 0;
    if (capacity >= needed && (capacity <= shrink_floor || capacity <= 4 * needed)) return capacity;
    if (capacity && capacity < needed) needed += needed / 4;
    if (needed > max_segment) return max_segment;
    return (needed + page - 1) / page * page;
}

static bool checked(xcb_connection_t *conn, xcb_void_cookie_t cookie) {
    xcb_generic_error_t *error = xcb_request_check(conn, cookie);
    bool ok = !error && !xcb_connection_has_error(conn);
    free(error);
    return ok;
}

// Mark each segment for deletion as soon as the server has either
// attached read-only or declined. Never publish a partially attached slot.
static bool attach(RuneX11Upload *u, size_t size) {
    xcb_shm_seg_t segment = xcb_generate_id(u->conn);
    if (segment == UINT32_MAX) return false;
    int id = shmget(IPC_PRIVATE, size, IPC_CREAT | IPC_EXCL | 0600);
    if (id < 0) return false;
    void *bytes = shmat(id, NULL, 0);
    bool attached = bytes != (void *)-1 && checked(u->conn, xcb_shm_attach_checked(u->conn, segment, id, 1));
    int result;
    do { result = shmctl(id, IPC_RMID, NULL); } while (result < 0 && errno == EINTR);
    if (!attached || result < 0) {
        if (attached) xcb_shm_detach(u->conn, segment);
        if (bytes != (void *)-1) shmdt(bytes);
        return false;
    }
    u->segment = segment;
    u->bytes = bytes;
    u->capacity = size;
    return true;
}

static void release_segment(RuneX11Upload *u) {
    if (!u->bytes) return;
    if (u->conn && !u->pending) {
        xcb_shm_detach(u->conn, u->segment);
        xcb_flush(u->conn);
    }
    shmdt(u->bytes);
    u->segment = 0;
    u->bytes = NULL;
    u->capacity = 0;
}

static void disable_shm(RuneX11Upload *u) {
    // If a round-trip failed, abandon the connection and mapping. The
    // server still holds its own mapping until it retires its requests.
    if (u->conn) xcb_disconnect(u->conn);
    u->conn = NULL;
    release_segment(u);
    u->pending = false;
}

static bool probe(RuneX11Upload *u) {
    u->conn = xcb_connect(DisplayString(u->display), NULL);
    if (!u->conn || xcb_connection_has_error(u->conn)) return false;
    const xcb_query_extension_reply_t *ext = xcb_get_extension_data(u->conn, &xcb_shm_id);
    if (!ext || !ext->present) return false;
    u->completion = ext->first_event + XCB_SHM_COMPLETION;
    u->bad_seg = ext->first_error + XCB_SHM_BAD_SEG;
    xcb_shm_query_version_reply_t *version =
        xcb_shm_query_version_reply(u->conn, xcb_shm_query_version(u->conn), NULL);
    bool supported = version && version->major_version >= 1;
    free(version);
    if (!supported || !attach(u, page)) return false;
    release_segment(u);
    u->shm_gc = xcb_generate_id(u->conn);
    return u->shm_gc != UINT32_MAX &&
        checked(u->conn, xcb_create_gc_checked(u->conn, u->shm_gc, u->window, 0, NULL));
}

static void handle_event(RuneX11Upload *u, const xcb_generic_event_t *event) {
    if (!event->response_type) {
        const xcb_generic_error_t *error = (const xcb_generic_error_t *)event;
        // X11 carries only the low 16 bits of each sequence in its events.
        bool matches = u->pending &&
            (uint16_t)(error->sequence - u->first_seq) <= (uint16_t)(u->last_seq - u->first_seq);
        if (matches || error->error_code == u->bad_seg) {
            u->repaint = true;
            if (matches && error->sequence == u->last_seq) u->pending = false;
        }
    } else if (event->response_type == u->completion && u->pending) {
        const xcb_shm_completion_event_t *done = (const xcb_shm_completion_event_t *)event;
        if (done->shmseg == u->segment && done->sequence == u->last_seq) u->pending = false;
    }
}

static void poll_transfer(RuneX11Upload *u) {
    xcb_generic_event_t *event;
    while ((event = xcb_poll_for_event(u->conn))) {
        handle_event(u, event);
        free(event);
    }
}

static void wait_idle(RuneX11Upload *u) {
    if (!u->conn || !u->pending) return;
    poll_transfer(u);
    if (u->pending) {
        // The reply fences all earlier requests. Drain asynchronous errors
        // before reusing the bytes even if no completion was delivered.
        xcb_get_input_focus_reply_t *reply =
            xcb_get_input_focus_reply(u->conn, xcb_get_input_focus(u->conn), NULL);
        poll_transfer(u);
        if (reply) u->pending = false;
        else u->repaint = true;
        free(reply);
    }
    if (xcb_connection_has_error(u->conn)) u->repaint = true;
    if (u->repaint) disable_shm(u);
}

bool rune_x11_upload_owed(RuneX11Upload *u, bool wait) {
    if (!u) return false;
    if (u->conn && u->pending) {
        if (wait) wait_idle(u);
        else {
            poll_transfer(u);
            if (xcb_connection_has_error(u->conn)) u->repaint = true;
            if (u->repaint && !u->pending) disable_shm(u);
        }
    }
    return u->repaint;
}

static bool send_shm(RuneX11Upload *u, const uint8_t *pixels, int width, int height, int stride,
                     const Rect *rects, unsigned count) {
    size_t row = (size_t)width * 4;
    size_t capacity = allocation_size(u->capacity, row * height);
    if (!capacity) return false;
    if (capacity != u->capacity) {
        release_segment(u);
        if (!attach(u, capacity)) return false;
    }
    // Copy just the planned rectangles from Swift's retained BGRA target.
    // The target may have padding. MIT-SHM always reads full-width rows.
    for (unsigned i = 0; i < count; ++i) {
        Rect r = rects[i];
        size_t left = r.x0 * 4;
        size_t span = (r.x1 - r.x0) * 4;
        if (span == row && row == (size_t)stride) {
            memcpy(u->bytes + r.y0 * row, pixels + r.y0 * row, (r.y1 - r.y0) * row);
        } else {
            for (size_t y = r.y0; y < r.y1; ++y)
                memcpy(u->bytes + y * row + left, pixels + y * stride + left, span);
        }
    }
    for (unsigned i = 0; i < count; ++i) {
        Rect r = rects[i];
        xcb_void_cookie_t cookie = xcb_shm_put_image(u->conn, u->window, u->shm_gc,
            width, height, r.x0, r.y0, r.x1 - r.x0, r.y1 - r.y0, r.x0, r.y0,
            u->depth, XCB_IMAGE_FORMAT_Z_PIXMAP, i + 1 == count, u->segment, 0);
        if (!i) u->first_seq = (uint16_t)cookie.sequence;
        u->last_seq = (uint16_t)cookie.sequence;
    }
    u->pending = true;
    return xcb_flush(u->conn) > 0;
}

RuneX11Upload *rune_x11_upload_create(Display *display, Window window, XWindowAttributes *attrs) {
    if (ImageByteOrder(display) != LSBFirst || !XGetWindowAttributes(display, window, attrs)) return NULL;
    Visual *visual = attrs->visual;
    if ((attrs->depth != 24 && attrs->depth != 32) || visual->class != TrueColor ||
        visual->red_mask != 0xff0000 || visual->green_mask != 0xff00 || visual->blue_mask != 0xff)
        return NULL;
    int count = 0;
    XPixmapFormatValues *formats = XListPixmapFormats(display, &count);
    int pad = 0;
    for (int i = 0; formats && i < count; ++i)
        if (formats[i].depth == attrs->depth && formats[i].bits_per_pixel == 32) pad = formats[i].scanline_pad;
    if (formats) XFree(formats);
    if (!pad) return NULL;
    RuneX11Upload *u = calloc(1, sizeof *u);
    if (!u) return NULL;
    u->display = display;
    u->window = window;
    u->visual = visual;
    u->depth = attrs->depth;
    u->gc = XCreateGC(display, window, 0, NULL);
    if (!u->gc) { free(u); return NULL; }
    const uint16_t one = 1;
    if (*(const uint8_t *)&one && (pad == 8 || pad == 16 || pad == 32) && !probe(u)) disable_shm(u);
    return u;
}

int32_t rune_x11_upload_present(RuneX11Upload *u, const uint8_t *pixels, int width, int height,
                                int stride, const uint32_t *rects, uint32_t count) {
    if (!u || !pixels || !rects || !count || width <= 0 || height <= 0 ||
        width > INT16_MAX || height > INT16_MAX || stride < width * 4 || height > max_segment / stride)
        return -1;

    Rect plan[max_input];
    unsigned n = plan_rects(rects, count, width, height, plan);
    if (!n) return -1;
    wait_idle(u);
    if (u->conn) {
        if (send_shm(u, pixels, width, height, stride, plan, n)) return 1;
        disable_shm(u);
        u->repaint = true;
    }
    if (u->repaint) {
        // Damage may cover only a small part of the failed submission.
        plan[0] = (Rect){0, 0, (uint32_t)width, (uint32_t)height};
        n = 1;
    }
    XImage *image = XCreateImage(u->display, u->visual, u->depth, ZPixmap, 0, (char *)pixels,
                                 (unsigned)width, (unsigned)height, 32, stride);
    if (!image) return -1;
    // Xlib packs sub-width rows and splits requests to the server's maximum
    // size. Its XImage borrows the Swift buffer only until XPutImage returns.
    for (unsigned i = 0; i < n; ++i) {
        Rect r = plan[i];
        XPutImage(u->display, u->window, u->gc, image, r.x0, r.y0, r.x0, r.y0,
                  r.x1 - r.x0, r.y1 - r.y0);
    }
    image->data = NULL;
    XDestroyImage(image);
    XFlush(u->display);
    u->repaint = false;
    return 1;
}

void rune_x11_upload_trim(RuneX11Upload *u, bool retired) {
    if (!u) return;
    wait_idle(u);
    release_segment(u);
    if (retired) {
        // No pending CPU request may paint over the first GPU submission.
        if (!u->conn) XSync(u->display, False);
        disable_shm(u);
    }
}

void rune_x11_upload_destroy(RuneX11Upload *u) {
    if (!u) return;
    wait_idle(u);
    disable_shm(u);
    XFreeGC(u->display, u->gc);
    free(u);
}
#endif
