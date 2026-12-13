// Exercise the private presentation state as well as actual X11 pixels.
#include "../../../Sources/CRuneLinux/X11CPUUpload.c"
#include <assert.h>
#include <stdio.h>

static void plans(void) {
    Rect out[max_input];
    const uint32_t corners[] = {16,1024,80,1056, 1856,0,1920,32};
    assert(plan_rects(corners, 2, 1920, 1080, out) == 2);
    assert(out[0].x0 == 1856 && out[1].x0 == 16 && area(out[0]) + area(out[1]) == 4096);
    const uint32_t bars[] = {0,0,1920,32, 0,0,32,1080};
    assert(plan_rects(bars, 2, 1920, 1080, out) == 2);
    const uint32_t near[] = {0,0,64,32, 64,0,128,32, 16,8,48,24, 144,0,208,32};
    assert(plan_rects(near, 4, 1920, 1080, out) == 1 && area(out[0]) == 208 * 32);
    const uint32_t dense[] = {100,100,300,300, 300,100,500,300, 100,300,300,500};
    assert(plan_rects(dense, 3, 1920, 1080, out) == 1 && area(out[0]) == 400 * 400);
    const uint32_t clip[] = {1000,0,1100,50, 50,50,50,90, 980,980,1200,1200};
    assert(plan_rects(clip, 3, 1000, 1000, out) == 1 && area(out[0]) == 400);
    uint32_t tiles[65 * 4];
    for (unsigned i = 0; i < 65; ++i) {
        uint32_t *r = tiles + i * 4;
        r[0] = (i % 5) * 200;
        r[1] = (i / 5) * 200;
        r[2] = r[0] + 32;
        r[3] = r[1] + 32;
    }
    assert(plan_rects(tiles, 25, 1000, 1000, out) == max_rects);
    assert(plan_rects(tiles, 65, 1000, 3000, out) == 1);
    assert(allocation_size(0, 0) == 0 && allocation_size(0, max_segment + 1) == 0);
    assert(allocation_size(0, 1) == page && allocation_size(0, page + 1) == 2 * page);
    assert(allocation_size(4096, 32768) == 40960);
    assert(allocation_size(40960, 4096) == 40960);
    assert(allocation_size(40960, max_segment - 1) == max_segment);
    assert(allocation_size(shrink_floor, 1) == shrink_floor);
    assert(allocation_size(2 * shrink_floor, shrink_floor / 2) == 2 * shrink_floor);
    assert(allocation_size(2 * shrink_floor, shrink_floor / 2 - 1) == shrink_floor / 2);
}

static void sequences(void) {
    RuneX11Upload u = {.segment = 40, .completion = 72, .bad_seg = 130,
                       .pending = true, .first_seq = 65534, .last_seq = 1};
    xcb_shm_completion_event_t done = {.response_type = 72, .sequence = 1, .shmseg = 99};
    handle_event(&u, (xcb_generic_event_t *)&done);
    assert(u.pending);
    done.shmseg = 40;
    done.sequence = 65535;
    handle_event(&u, (xcb_generic_event_t *)&done);
    assert(u.pending);
    xcb_generic_error_t error = {.sequence = 65533, .error_code = 9};
    handle_event(&u, (xcb_generic_event_t *)&error);
    assert(!u.repaint);
    error.sequence = 0;
    handle_event(&u, (xcb_generic_event_t *)&error);
    assert(u.repaint && u.pending);
    done.sequence = 1;
    handle_event(&u, (xcb_generic_event_t *)&done);
    assert(!u.pending);
    u.repaint = false;
    error.error_code = u.bad_seg;
    handle_event(&u, (xcb_generic_event_t *)&error);
    assert(u.repaint);
}

static unsigned long pixel(RuneX11Upload *u, int x, int y) {
    wait_idle(u);
    XImage *image = XGetImage(u->display, u->window, x, y, 1, 1, AllPlanes, ZPixmap);
    assert(image);
    unsigned long rgb = XGetPixel(image, 0, 0) & 0xffffff;
    XDestroyImage(image);
    return rgb;
}

static void draw(bool shared) {
    enum { width = 704, height = 480, pitch = width + 12 };
    Display *d = XOpenDisplay(NULL);
    assert(d);
    Window window = XCreateSimpleWindow(d, DefaultRootWindow(d), 0, 0, width, height, 0, 0, 0);
    XMapWindow(d, window);
    XSync(d, False);
    XWindowAttributes attrs;
    RuneX11Upload *u = rune_x11_upload_create(d, window, &attrs);
    assert(u && !!u->conn == shared);
    XEvent sentinel = {.type = ClientMessage};
    XPutBackEvent(d, &sentinel);
    uint32_t *pixels = calloc(height * pitch, sizeof *pixels);
    assert(pixels);
    const uint32_t full[] = {0,0,width,height};
    const uint32_t dirty[] = {0,0,20,20, width-20,height-20,width,height};
    const uint8_t *bytes = (const uint8_t *)pixels;
    assert(rune_x11_upload_present(u, bytes, width, height, 1, full, 1) == -1);
    for (int i = 0; i < height * pitch; ++i) pixels[i] = 0x011223;
    assert(rune_x11_upload_present(u, bytes, width, height, pitch * 4, full, 1) == 1);
    assert(!!u->pending == shared);
    // The host can immediately reuse its buffer. Modify pixels between
    // the two damaged regions too, to detect a bounding-box upload.
    for (int i = 0; i < height * pitch; ++i) pixels[i] = 0x445566;
    pixels[(height - 1) * pitch + width - 1] = 0xabcdef;
    assert(rune_x11_upload_present(u, bytes, width, height, pitch * 4, dirty, 2) == 1);
    assert(pixel(u, 0, 0) == 0x445566 && pixel(u, width - 1, height - 1) == 0xabcdef);
    assert(pixel(u, 300, 200) == 0x011223);
    assert(!u->pending && !!u->conn == shared);
    assert(XCheckTypedEvent(d, ClientMessage, &sentinel));
    rune_x11_upload_trim(u, false);
    assert(!u->bytes && !u->capacity);
    const uint32_t small[] = {0,0,64,32};
    assert(rune_x11_upload_present(u, bytes, 64, 32, pitch * 4, small, 1) == 1);
    assert(rune_x11_upload_present(u, bytes, width, height, pitch * 4, full, 1) == 1);
    assert(pixel(u, 300, 200) == 0x445566);
    if (shared) {
        assert(u->bytes && u->conn);
        // Retire the server-side segment early to produce an asynchronous
        // BadSeg. The next submit must repair the entire image over Xlib.
        assert(checked(u->conn, xcb_shm_detach_checked(u->conn, u->segment)));
        pixels[200 * pitch + 300] = 0x771122;
        assert(rune_x11_upload_present(u, bytes, width, height, pitch * 4, dirty, 2) == 1);
        (void)rune_x11_upload_owed(u, false);
        assert(rune_x11_upload_owed(u, true));
        assert(rune_x11_upload_present(u, bytes, width, height, pitch * 4, dirty, 2) == 1);
        assert(!rune_x11_upload_owed(u, true));
        assert(!u->conn && !u->pending && !u->bytes && !u->repaint);
        assert(pixel(u, 300, 200) == 0x771122);
    }
    rune_x11_upload_destroy(u);
    u = rune_x11_upload_create(d, window, &attrs);
    assert(u && !!u->conn == shared);
    assert(rune_x11_upload_present(u, bytes, width, height, pitch * 4, full, 1) == 1);
    rune_x11_upload_trim(u, true);
    assert(!u->pending && !u->bytes && !u->conn);
    rune_x11_upload_destroy(u);
    XDestroyWindow(d, window);
    XCloseDisplay(d);
    free(pixels);
}

int main(int argc, char **argv) {
    assert(argc == 2);
    plans();
    sequences();
    draw(!strcmp(argv[1], "shm"));
    printf("X11 CPU uploads (%s) passed\n", argv[1]);
    return 0;
}
