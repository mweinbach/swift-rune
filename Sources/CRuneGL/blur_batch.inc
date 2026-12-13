/* A batch reads a single snapshot. Mips are separate attachments, so
 * each down/up pass can visit all of its members without a feedback loop. */
static int valid_tile(const RuneGLBackdrop *t, int w, int h) {
    return t->levels > 0 && t->levels < MIP_COUNT &&
           t->share >= 0 && t->share <= 1 && isfinite(t->origin_x) && isfinite(t->origin_y) &&
           isfinite(t->left) && isfinite(t->top) && isfinite(t->right) && isfinite(t->bottom) &&
           t->right > t->left && t->bottom > t->top &&
           t->tile_width > 0 && t->tile_height > 0 &&
           !(t->tile_x % BUCKET || t->tile_y % BUCKET || t->tile_width % BUCKET || t->tile_height % BUCKET) &&
           (uint64_t)t->tile_x + t->tile_width <= (uint32_t)w &&
           (uint64_t)t->tile_y + t->tile_height <= (uint32_t)h;
}

static void packed_uniforms(RuneGLBlur *b, const RuneGLBackdrop *t, int mip, int first,
                            int width, int height, int pw, int ph) {
    const RuneGLAPI *gl = b->gl;
    float ex = (float)(2*pw), ey = (float)(2*ph);
    float x = t->origin_x - 2.0f*t->tile_x;
    float y = t->origin_y - 2.0f*t->tile_y;
    if (first) {
        gl->Uniform4f(b->region, t->left/width, t->top/height, t->right/width, t->bottom/height);
        gl->Uniform4f(b->map, ex/width, ey/height, x/width, y/height);
    } else {
        gl->Uniform4f(b->region, (t->left-x)/ex, (t->top-y)/ey, (t->right-x)/ex, (t->bottom-y)/ey);
        gl->Uniform4f(b->map, 1, 1, 0, 0);
    }
    int width_m = (int)(t->tile_width >> mip), height_m = (int)(t->tile_height >> mip);
    float k = (float)(2 << mip);
    int x0 = (int)fminf(width_m-1, fmaxf(0, floorf((t->left-t->origin_x)/k) - 2));
    int y0 = (int)fminf(height_m-1, fmaxf(0, floorf((t->top-t->origin_y)/k) - 2));
    int x1 = (int)fminf(width_m, fmaxf(x0 + 1, ceilf((t->right-t->origin_x)/k) + 2));
    int y1 = (int)fminf(height_m, fmaxf(y0 + 1, ceilf((t->bottom-t->origin_y)/k) + 2));
    int left = (int)(t->tile_x >> mip) + x0;
    int bottom = (ph >> mip) - (int)(t->tile_y >> mip) - y1;
    gl->Scissor(left, bottom, x1 - x0, y1 - y0);
}

int rune_gl_blur_batch(RuneGLBlur *b, GLenum format, int width, int height, GLuint source,
                       const float *rect, const RuneGLBackdrop *group, size_t count, size_t member,
                       int generate, RuneGLBackdropStats *stats, GLuint *result, char *error, size_t capacity) {
    if (!b || !group || !rect || !result || !stats || !count || count > 32 || member >= count ||
        width <= 0 || height <= 0 || group->pyramid_width > 16384 || group->pyramid_height > 16384)
        return fail(error, capacity, "Invalid Rune backdrop batch");
    int pw = (int)group->pyramid_width, ph = (int)group->pyramid_height;
    int levels = 0;
    for (size_t i = 0; i < count; i++) {
        if (!valid_tile(&group[i], pw, ph)) return fail(error, capacity, "Invalid Rune backdrop tile");
        if ((int)group[i].levels > levels) levels = (int)group[i].levels;
    }
    const RuneGLAPI *gl = b->gl;
    if (!resize_target(b, &b->output, width, height, format, error, capacity)) return 0;
    gl->UseProgram(b->program);
    gl->BindVertexArray(b->vao);
    gl->Disable(GL_BLEND);
    gl->Disable(GL_SCISSOR_TEST);
    if (generate) {
        invalidate_pyramid(b);
        /* Hysteresis is two-dimensional. A retained panorama must not
         * multiply the cost of a subsequent tall, narrow batch. */
        int last_w = b->down[0].width, last_h = b->down[0].height;
        int grown_w = last_w > pw ? last_w : pw, grown_h = last_h > ph ? last_h : ph;
        if ((uint64_t)grown_w*grown_h <= (uint64_t)pw*ph*4) { pw = grown_w; ph = grown_h; }
        for (int i = 0; i <= levels; ++i) {
            if (!resize_target(b, &b->down[i], pw >> i, ph >> i, format, error, capacity)) return 0;
            if (i < levels && !resize_target(b, &b->up[i], pw >> i, ph >> i, format, error, capacity)) return 0;
        }
        gl->Enable(GL_SCISSOR_TEST);
        for (int i = 0; i <= levels; ++i) {
            for (size_t j = 0; j < count; ++j) {
                const RuneGLBackdrop *tile = &group[j];
                if ((int)tile->levels < i) continue;
                packed_uniforms(b, tile, i, i == 0, width, height, pw, ph);
                draw(b, DOWN, &b->down[i], i == 0 ? source : b->down[i-1].texture, 0);
            }
        }
        for (int i = levels-1; i >= 0; --i) {
            for (size_t j = 0; j < count; ++j) {
                const RuneGLBackdrop *tile = &group[j];
                if ((int)tile->levels <= i) continue;
                int start = (int)tile->levels == i+1;
                GLuint coarse = start ? b->down[i+1].texture : b->up[i+1].texture;
                packed_uniforms(b, tile, i, 0, width, height, pw, ph);
                gl->Uniform1f(b->blend, start ? tile->share : 1.0f);
                draw(b, UP, &b->up[i], coarse, b->down[i].texture);
            }
        }
        gl->Disable(GL_SCISSOR_TEST);
        stats->batches++;
        stats->passes += (uint32_t)(2*levels+1);
        stats->epoch = b->epoch;
    } else {
        if (!b->up[0].texture || b->up[0].format != format || b->up[0].width < pw || b->up[0].height < ph)
            return fail(error, capacity, "The Rune backdrop pyramid was retired");
        pw = b->up[0].width;
        ph = b->up[0].height;
    }
    const RuneGLBackdrop *tile = &group[member];
    float x = tile->origin_x - 2.0f*tile->tile_x, y = tile->origin_y - 2.0f*tile->tile_y;
    gl->Uniform4f(b->map, (float)width/(2*pw), (float)height/(2*ph), -x/(2*pw), -y/(2*ph));
    resolve(b, &b->output, RESOLVE, b->up[0].texture, rect[0]-1, rect[1]-1, rect[0]+rect[2]+1, rect[1]+rect[3]+1);
    *result = b->output.texture;
    stats->composites++;
    return 1;
}
