// Two temporary filters, then one persistent output per packed depth page.
// Captures use the same format policy and viewport convention as isolated
// targets. They are independent of the cached, evictable layer identities.
int rune_layers_atlas_resize(RuneGLLayers *layers, size_t pages) {
    if (!layers || pages > SIZE_MAX / sizeof(Target) - 2) return 0;
    layers->atlas_active = NULL;
    size_t count = pages ? pages + 2 : 0;
    if (count == layers->atlas_count) return 1;
    if (count > layers->atlas_count) {
        Target *p = realloc(layers->atlas, count * sizeof(*p));
        if (!p) return 0;
        memset(p + layers->atlas_count, 0, (count - layers->atlas_count) * sizeof(*p));
        layers->atlas = p;
    } else {
        for (size_t i = count; i < layers->atlas_count; ++i) release_target(layers, &layers->atlas[i]);
        if (!count) {
            free(layers->atlas);
            layers->atlas = NULL;
        }
    }
    layers->atlas_count = count;
    return 1;
}

int rune_layers_atlas_size(RuneGLLayers *layers, size_t index, uint32_t w, uint32_t h,
                           char *error, size_t capacity) {
    const uint32_t maximum = layers->max_texture_size < 8192 ?
        (uint32_t)layers->max_texture_size : 8192u;
    if (index >= layers->atlas_count || w > maximum || h > maximum) return 0;
    Target *t = &layers->atlas[index];
    if (!w || !h) {
        release_target(layers, t);
        return 1;
    }
    // Match atlasPageSize for the persistent capture pages. Staggered
    // entrances should not reallocate a full sheet at every bucket boundary.
    if (index >= 2 && t->width > 0 && t->height > 0 && t->format == layers->format) {
        const uint64_t need = (uint64_t)w * h;
        const uint64_t window = (uint64_t)layers->width * layers->height * 2;
        uint64_t limit = need * 4;
        if (window && window < limit) limit = window < need ? need : window;
        uint32_t x = (uint32_t)t->width, y = (uint32_t)t->height;
        if (x < w) x *= 2;
        if (y < h) y *= 2;
        if (x < w) x = w;
        if (y < h) y = h;
        if (x > maximum) x = maximum;
        if (y > maximum) y = maximum;
        if ((uint64_t)x * y <= limit) { w = x; h = y; }
    }
    if (t->width != (int)w || t->height != (int)h || t->format != layers->format) {
        release_target(layers, t);
        if (!ensure_size(layers, t, 0, 0, (int)w, (int)h, layers->format, error, capacity)) return 0;
    }
    return 1;
}

// A clear precedes every write to a page. Invalidate before drawing and
// publish all page signatures together only after a successful prepass.
int rune_layers_atlas_match(RuneGLLayers *layers, size_t slot, const uint32_t *run) {
    Target *t = &layers->atlas[slot];
    int matches = (t->rendered[0] | t->rendered[1]) &&
        t->rendered[0] == (run[2] | ((uint64_t)run[5] << 32)) &&
        t->rendered[1] == (run[6] | ((uint64_t)run[7] << 32));
    t->rendered[0] = t->rendered[1] = 0;
    return matches;
}

void rune_layers_atlas_seal(RuneGLLayers *layers, size_t slot, const uint32_t *run) {
    Target *t = &layers->atlas[slot];
    t->rendered[0] = run[2] | ((uint64_t)run[5] << 32);
    t->rendered[1] = run[6] | ((uint64_t)run[7] << 32);
}

int rune_layers_atlas_bind(RuneGLLayers *layers, size_t index, int clear) {
    if (index >= layers->atlas_count || !layers->atlas[index].fbo) return 0;
    Target *t = &layers->atlas[index];
    layers->atlas_active = t;
    layers->gl->Disable(GL_SCISSOR_TEST);
    layers->gl->Viewport(0, 0, t->width, t->height);
    if (clear) clear_target(layers, *t, 0, 0, 0, 0);
    else {
        layers->gl->BindFramebuffer(GL_FRAMEBUFFER, t->fbo);
        rune_gl_note_render_pass(layers->gl);
    }
    rune_cache_record_pass(layers->cache);
    return 1;
}

GLuint rune_layers_atlas_texture(const RuneGLLayers *layers, size_t index) {
    return index < layers->atlas_count ? layers->atlas[index].texture : 0;
}

void rune_layers_atlas_finish(RuneGLLayers *layers) {
    layers->atlas_active = NULL;
    const Target *target = &layers->levels[layers->depth].target;
    layers->gl->Disable(GL_SCISSOR_TEST);
    layers->gl->BindFramebuffer(GL_FRAMEBUFFER, target->fbo);
    layers->gl->Viewport(0, 0, target->width, target->height);
}
