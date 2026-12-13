/* Retain the old root while the new frame takes shape. GL forbids
 * overlapping blits on one attachment. Coordinates in the scene are
 * top-down, whereas GL framebuffer coordinates run from the bottom. */
static void copy_scroll_rect(const RuneGLAPI *gl, int height, int sx, int sy,
                             int dx, int dy, int w, int h) {
    gl->BlitFramebuffer(sx, height-sy-h, sx+w, height-sy, dx, height-dy-h,
                        dx+w, height-dy, GL_COLOR_BUFFER_BIT, GL_NEAREST);
}

static void copy_clean_strip(const RuneGLAPI *gl, int height, const int32_t *edges,
                             int count, int left, int top, int right, int bottom) {
    if (left >= right || top >= bottom) return;
    for (int i = 0; i < count; i++) {
        const int32_t *r = edges + i * 4;
        if (r[0] <= left && r[1] <= top && r[2] >= right && r[3] >= bottom) return;
    }
    copy_scroll_rect(gl, height, left, top, left, top, right-left, bottom-top);
}

int rune_layers_scroll(RuneGLLayers *layers, RuneGLScrollBlit blit, const int32_t *edges, int count) {
    if (!layers || !layers->capacity || !edges || count < 1 || count > 8) return 0;
    const Target front = layers->levels[0].target;
    uint32_t width = (uint32_t)front.width, height = (uint32_t)front.height;
    if (!front.fbo || !blit.width || !blit.height ||
        target_bytes(front) > (UINT64_C(32) << 20) ||
        blit.width > width || blit.height > height ||
        blit.src_x > width - blit.width || blit.dst_x > width - blit.width ||
        blit.src_y > height - blit.height || blit.dst_y > height - blit.height ||
        (blit.src_x == blit.dst_x && blit.src_y == blit.dst_y)) return 0;

    const RuneGLAPI *gl = layers->gl;
    if (!ensure_size(layers, &layers->scroll_back, 0, 0, front.width, front.height, front.format, NULL, 0)) {
        gl->BindFramebuffer(GL_FRAMEBUFFER, front.fbo);
        return 0;
    }
    gl->Disable(GL_SCISSOR_TEST);
    gl->BindFramebuffer(GL_READ_FRAMEBUFFER, front.fbo);
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, layers->scroll_back.fbo);
    int raw_srgb = !layers->es && front.format == GL_SRGB8_ALPHA8;
    if (raw_srgb) gl->Disable(GL_FRAMEBUFFER_SRGB);
    copy_scroll_rect(gl, front.height, (int)blit.src_x, (int)blit.src_y,
                     (int)blit.dst_x, (int)blit.dst_y, (int)blit.width, (int)blit.height);
    int x = (int)blit.dst_x, y = (int)blit.dst_y, x1 = x + (int)blit.width, y1 = y + (int)blit.height;
    copy_clean_strip(gl, front.height, edges, count, 0, 0, front.width, y);
    copy_clean_strip(gl, front.height, edges, count, 0, y1, front.width, front.height);
    copy_clean_strip(gl, front.height, edges, count, 0, y, x, y1);
    copy_clean_strip(gl, front.height, edges, count, x1, y, front.width, y1);
    if (raw_srgb) gl->Enable(GL_FRAMEBUFFER_SRGB);
    layers->levels[0].target = layers->scroll_back;
    layers->scroll_back = front;
    layers->scroll_idle = 0;
    gl->BindFramebuffer(GL_FRAMEBUFFER, layers->levels[0].target.fbo);
    return 1;
}

void rune_layers_scroll_idle(RuneGLLayers *layers, int partial) {
    if (layers && layers->scroll_back.texture && (!partial || ++layers->scroll_idle >= 30)) {
        release_target(layers, &layers->scroll_back);
        layers->scroll_idle = 0;
    }
}
