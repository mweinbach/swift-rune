/* A GPU-backed ImageAtlas owns the shelf placements but need not retain
 * a second, dense copy of every texture. Allocating a fresh page clears
 * holes, and a height-only grow can keep all previously uploaded rows. */
static Atlas *sparse_image_page(RuneGL *r, size_t page) {
    if (!r || r->drawing || page >= r->image_pages.count) return NULL;
    return page ? &r->image_pages.extra[page - 1] : &r->images;
}

/* Allocate the replacement first. A failed R8 trim must leave both
 * the old texture and the caller's revision receipts untouched. */
static int replace_atlas_page(RuneGL *r, Atlas *slot, int width, int height, int rows,
                              int glyph, char *error, size_t size) {
    const RuneGLAPI *gl = &r->gl;
    const GLenum internal = glyph ? GL_R8 : rows > 0 ? slot->internal_format :
        (r->plain_image_pages ? GL_RGBA8 : GL_SRGB8_ALPHA8);
    const int copy = rows > 0;
    Atlas next = {0};
    prepare_unpack(gl, 0);
    gl->ActiveTexture(glyph ? GL_TEXTURE0 : GL_TEXTURE1);
    set_atlas_params(gl, &next);
    gl->TexImage2D(GL_TEXTURE_2D, 0, (GLint)internal, width, height, 0, glyph ? GL_RED : GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    if (!next.texture || !check_gl(gl, "Allocating Rune atlas page", error, size)) {
        if (next.texture) gl->DeleteTextures(1, &next.texture);
        return 0;
    }
    next.width = width;
    next.height = height;
    next.internal_format = internal;

    GLuint fbo[2] = {0};
    GLint read, draw;
    gl->GetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &read);
    gl->GetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &draw);
    gl->GenFramebuffers(copy ? 2 : 1, fbo);
    int ok = 0, copied = 0;
    if (fbo[0]) {
        gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, fbo[0]);
        gl->FramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, next.texture, 0);
        ok = gl->CheckFramebufferStatus(GL_DRAW_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
        if (ok) {
            GLint scissor = 0, srgb = 0;
            gl->GetIntegerv(GL_SCISSOR_TEST, &scissor);
            if (!r->es) gl->GetIntegerv(GL_FRAMEBUFFER_SRGB, &srgb);
            if (srgb) gl->Disable(GL_FRAMEBUFFER_SRGB);
            if (scissor) gl->Disable(GL_SCISSOR_TEST);
            gl->Disable(GL_RASTERIZER_DISCARD);
            gl->ColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
            gl->ClearColor(0, 0, 0, 0);
            gl->Clear(GL_COLOR_BUFFER_BIT);
            if (copy && fbo[1]) {
                gl->BindFramebuffer(GL_READ_FRAMEBUFFER, fbo[1]);
                gl->FramebufferTexture2D(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, slot->texture, 0);
                if (gl->CheckFramebufferStatus(GL_READ_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE) {
                    gl->BlitFramebuffer(0, 0, width, rows, 0, 0, width, rows,
                                        GL_COLOR_BUFFER_BIT, GL_NEAREST);
                    copied = 1;
                }
            }
            if (srgb) gl->Enable(GL_FRAMEBUFFER_SRGB);
            if (scissor) gl->Enable(GL_SCISSOR_TEST);
        }
    }
    gl->BindFramebuffer(GL_READ_FRAMEBUFFER, (GLuint)read);
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)draw);
    gl->DeleteFramebuffers(copy ? 2 : 1, fbo);
    if (!check_gl(gl, "Preparing Rune atlas page", error, size) || !ok) {
        gl->DeleteTextures(1, &next.texture);
        if (!ok) return fail(error, size, "Rune atlas page framebuffer is incomplete");
        return 0;
    }
    if (glyph && copy && !copied) {
        gl->DeleteTextures(1, &next.texture);
        return fail(error, size, "Cannot preserve Rune glyph rows");
    }
    if (glyph && r->glyph_fill_attached == slot->texture) {
        gl->DeleteFramebuffers(1, &r->glyph_fill_target);
        r->glyph_fill_target = 0;
        r->glyph_fill_attached = 0;
    }
    if (slot->texture) gl->DeleteTextures(1, &slot->texture);
    *slot = next;
    if (!glyph) r->damage.valid = 0;
    return copied ? 2 : 1;
}

int rune_gl_reset_image_page(RuneGL *r, size_t page, int width, int height, int copy_rows,
                             char *error, size_t size) {
    Atlas *slot = sparse_image_page(r, page);
    if (!slot || width < 1 || height < 1 || width > r->max_texture_size || height > r->max_texture_size)
        return fail(error, size, "Invalid Rune image page");
    int copy = copy_rows && slot->texture && (slot->internal_format == GL_RGBA8 || slot->internal_format == GL_SRGB8_ALPHA8) &&
               width == slot->width && height > slot->height && slot->height > 0;
    return replace_atlas_page(r, slot, width, height, copy ? slot->height : 0, 0, error, size);
}

int rune_gl_trim_glyph_page(RuneGL *r, size_t page, int height, int rows, char *error, size_t size) {
    if (!r || r->drawing || (page && page >= r->glyph_pages.count))
        return fail(error, size, "Invalid Rune glyph page");
    Atlas *slot = page ? &r->glyph_pages.extra[page - 1] : &r->glyphs;
    if (!slot->texture || slot->internal_format != GL_R8 || height < 1 || height >= slot->height ||
        rows < 0 || rows > height)
        return fail(error, size, "Invalid Rune glyph page trim");
    return replace_atlas_page(r, slot, slot->width, height, rows, 1, error, size);
}

int rune_gl_upload_image_slot(RuneGL *r, size_t page, int x, int y, int width, int height,
                               const uint8_t *bytes, size_t count, char *error, size_t size) {
    Atlas *slot = sparse_image_page(r, page);
    if (!slot || !slot->texture || (slot->internal_format != GL_SRGB8_ALPHA8 && slot->internal_format != GL_RGBA8) || !bytes ||
        x < 0 || y < 0 || width < 1 || height < 1 || x > slot->width - width || y > slot->height - height ||
        (uint64_t)width * (uint64_t)height * 4 != count)
        return fail(error, size, "Rune image slot outside the allocated page");
    const RuneGLAPI *gl = &r->gl;
    prepare_unpack(gl, 0);
    gl->ActiveTexture(GL_TEXTURE1);
    gl->BindTexture(GL_TEXTURE_2D, slot->texture);
    gl->TexSubImage2D(GL_TEXTURE_2D, 0, x, y, width, height, GL_RGBA, GL_UNSIGNED_BYTE, bytes);
    /* The next frame must prove the region is relative to its submitted
     * page receipts. The raw C draw path remains conservative. */
    r->image_region_changed = 1;
    return check_gl(gl, "Writing Rune image slot", error, size);
}
