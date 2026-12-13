/* The driver sees one instanced draw for each contiguous page operation,
 * even if its tiles have different dimensions, kernels or reductions. */
enum {
    atlas_clear, atlas_capture, atlas_nested, atlas_direct_x, atlas_direct_y,
    atlas_prefilter, atlas_reduced_x, atlas_reduced_y, atlas_resolve, atlas_composite
};

static int draw_atlas_batch(RuneGL *r, const uint32_t *op, size_t slot, int mode) {
    const RuneGLAPI *gl = &r->gl;
    GLuint texture = rune_layers_atlas_texture(r->layers, slot);
    if (!texture) return 0;
    int x, y, w, h;
    rune_layers_target_geometry(r->layers, &x, &y, &w, &h);
    gl->Viewport(0, 0, w, h);
    gl->ActiveTexture(GL_TEXTURE1);
    gl->BindSampler(1, 0);
    gl->BindTexture(GL_TEXTURE_2D, texture);
    if (mode == 4) {
        gl->Enable(GL_BLEND);
        gl->BlendEquation(GL_FUNC_ADD);
        gl->BlendFunc(GL_ONE, GL_ONE_MINUS_SRC_ALPHA);
    } else {
        gl->Disable(GL_BLEND);
    }
    rune_production_batch(r->atlas_program, r->atlas_buffer, w, h, x, y,
                          op[3], op[4], 0, mode, 0, 0, r->fade_stops, NULL, NULL, NULL);
    return 1;
}

static int draw_atlas_prepass(RuneGL *r, int srgb, size_t instance_count, char *error, size_t capacity) {
    const RuneGLAPI *gl = &r->gl;
    uint32_t widths[2] = {0, 0}, heights[2] = {0, 0};
    size_t pages = 0;
    for (size_t i = 0; i < r->atlas_run_count; ++i) {
        const uint32_t *op = r->atlas_runs + i * 12;
        if (op[0] > atlas_composite || (op[0] == atlas_composite) != (i >= r->atlas_composites) ||
            op[3] > r->atlas_vertex_count || op[4] > r->atlas_vertex_count - op[3]) return 0;
        if (op[0] == atlas_clear) {
            if (op[1] != pages++ || op[4]) return 0;
        }
        if (op[1] >= pages || (op[0] == atlas_nested && op[2] >= op[1])) return 0;
        if (op[0] == atlas_composite && (op[5] >= op[6] || op[6] >= instance_count)) return 0;
        if (op[0] == atlas_direct_x || op[0] == atlas_prefilter ||
            op[0] == atlas_reduced_x || op[0] == atlas_reduced_y) {
            const int slot = op[0] == atlas_direct_x || op[0] == atlas_reduced_x;
            if (op[10] > widths[slot]) widths[slot] = op[10];
            if (op[11] > heights[slot]) heights[slot] = op[11];
        }
    }
    if (!rune_layers_atlas_resize(r->layers, pages) || !pages) return 0;
    for (size_t i = 0; i < 2; ++i)
        if (!rune_layers_atlas_size(r->layers, i, widths[i], heights[i], error, capacity)) return 0;
    if (!r->atlas_buffer) gl->GenBuffers(1, &r->atlas_buffer);
    gl->BindBuffer(GL_ARRAY_BUFFER, r->atlas_buffer);
    r->atlas_buffer_bytes = r->atlas_vertex_count * 128;
    gl->BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)r->atlas_buffer_bytes, r->atlas_vertices, GL_STREAM_DRAW);
    uint32_t skipped = 0;
    int reuse = 0;
    for (size_t i = 0; i < r->atlas_composites; ++i) {
        const uint32_t *op = r->atlas_runs + 12 * i;
        const size_t page = 2 + (size_t)op[1];
        if (op[0] == atlas_clear) {
            if (!op[10] || !op[11] || !rune_layers_atlas_size(r->layers, page, op[10], op[11], error, capacity)) return 0;
            reuse = rune_layers_atlas_match(r->layers, page, op);
            if (reuse) { ++skipped; continue; }
            if (!rune_layers_atlas_bind(r->layers, page, 1)) return 0;
            continue;
        }
        if (reuse) { ++skipped; continue; }
        if (op[0] == atlas_capture || op[0] == atlas_nested) {
            int x, y, w, h;
            rune_layers_target_geometry(r->layers, &x, &y, &w, &h);
            if (op[8] > (uint32_t)w || op[10] > (uint32_t)w-op[8] ||
                op[9] > (uint32_t)h || op[11] > (uint32_t)h-op[9]) return 0;
            if (op[10] == (uint32_t)w && op[11] == (uint32_t)h) gl->Disable(GL_SCISSOR_TEST);
            else {
                gl->Enable(GL_SCISSOR_TEST);
                gl->Scissor((int)op[8], h-(int)op[9]-(int)op[11], (int)op[10], (int)op[11]);
            }
            if (op[0] == atlas_nested) {
                if (!draw_atlas_batch(r, op, 2 + (size_t)op[2], 4)) return 0;
            } else {
                draw_visible_batch(r, r->atlas_vertices, 1, w, h, srgb, 1, op[3], op[4]);
            }
            continue;
        }
        size_t source, dest;
        int mode;
        switch (op[0]) {
        case atlas_direct_x: source = page; dest = 1; mode = 0; break;
        case atlas_direct_y: source = 1; dest = page; mode = 1; break;
        case atlas_prefilter: source = page; dest = 0; mode = 2; break;
        case atlas_reduced_x: source = 0; dest = 1; mode = 0; break;
        case atlas_reduced_y: source = 1; dest = 0; mode = 1; break;
        case atlas_resolve: source = 0; dest = page; mode = 3; break;
        default: return 0;
        }
        if (!rune_layers_atlas_bind(r->layers, dest, 0) || !draw_atlas_batch(r, op, source, mode)) return 0;
        ++r->atlas_stats.blur_passes;
    }
    r->atlas_stats.pages = (uint32_t)pages;
    r->atlas_stats.commands = (uint32_t)r->atlas_run_count - skipped;
    if (!check_gl(gl, "Rendering Rune blur atlas", error, capacity)) return 0;
    for (size_t i = 0; i < r->atlas_composites; ++i) {
        const uint32_t *op = r->atlas_runs + 12 * i;
        if (op[0] == atlas_clear) rune_layers_atlas_seal(r->layers, 2 + (size_t)op[1], op);
    }
    return 1;
}

static int prepare_blur_atlas(RuneGL *r, int srgb, size_t count, char *error, size_t capacity) {
    // The packed vertices have independent page runs, slot coordinates and
    // observer indices. Never apply the source stream's compact-glyph plan.
    const GLuint wide = r->instance_buffers[r->instance_slot];
    const size_t compact = r->compact.input.run_count;
    int batched = r->page_batches_active;
    RuneGLGlyphObserver observer = r->glyph_observer;
    r->compact.input.run_count = 0;
    r->page_batches_active = 0;
    r->glyph_observer = NULL;
    if (!r->atlas_buffer) r->gl.GenBuffers(1, &r->atlas_buffer);
    r->instance_buffers[r->instance_slot] = r->atlas_buffer;
    const int success = draw_atlas_prepass(r, srgb, count, error, capacity);
    r->instance_buffers[r->instance_slot] = wide;
    r->compact.input.run_count = compact;
    r->page_batches_active = batched;
    r->glyph_observer = observer;
    rune_layers_atlas_finish(r->layers);
    return success;
}
