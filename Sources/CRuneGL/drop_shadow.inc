/* Alpha-cast layers. Intermediate alpha is always linear R8, independent of
 * the transfer used for RGB. A placement change can reuse a blurred mask. */
typedef struct {
    float xy[2], sigma, color[4];
    int slot;
} ShadowEntry;

typedef struct {
    const Target *source;
    const float *logical;
    float origin[2], size[2];
    int additive, count, slots;
    ShadowEntry entries[16];
    float sigma[16], map[16][4];
    ShadowMask *mask[16];
} ShadowPlan;

static int shadow_read_plan(RuneGLLayers *layers, Level *child, const float *logical,
                            ShadowPlan *plan) {
    const FrameStyle *style = &child->style;
    const float *head = style->filter;
    if (!isfinite(head[6]) || head[6] < 1 || head[6] > 16 || floorf(head[6]) != head[6]) return 0;
    *plan = (ShadowPlan){.source = &child->target, .logical = logical, .additive = style->additive,
                         .count = (int)head[6]};
    float e[4] = {head[11], head[19], head[27], head[35]};
    if (head[7] == 1 && e[2] > e[0] && e[3] > e[1] &&
        e[0] >= logical[0] - .5f && e[1] >= logical[1] - .5f &&
        e[2] <= logical[0] + logical[2] + .5f && e[3] <= logical[1] + logical[3] + .5f) {
        plan->origin[0] = e[0]; plan->origin[1] = e[1];
        plan->size[0] = ceilf(e[2] - e[0]); plan->size[1] = ceilf(e[3] - e[1]);
    } else {
        memcpy(plan->origin, logical, 2 * sizeof(float));
        memcpy(plan->size, logical + 2, 2 * sizeof(float));
    }
    for (int at = 0; at < plan->count; at += 4) {
        size_t index = style->filter_index + (size_t)at / 4;
        if (index >= layers->filter_count) return 0;
        const uint32_t *record = layers->filters + 42 * index;
        if (record[0] != layers->plans[child->plan_index].begin || record[1] != 8) return 0;
        float rows[40];
        memcpy(rows, record + 2, sizeof rows);
        int n = plan->count - at < 4 ? plan->count - at : 4;
        if (rows[4] != at || rows[5] != n || rows[6] != plan->count) return 0;
        for (int j = 0; j < n; ++j) {
            const float *geo = rows + 8 + 8 * j;
            for (int k = 0; k < 8; ++k) if (!isfinite(geo[k])) return 0;
            ShadowEntry *entry = &plan->entries[at+j];
            memcpy(entry->xy, geo, sizeof entry->xy);
            memcpy(entry->color, geo + 4, sizeof entry->color);
            entry->sigma = fminf(64, fmaxf(0, geo[2]));
            entry->slot = -1;
            if (entry->sigma > 0) {
                int k = 0;
                while (k < plan->slots && plan->sigma[k] != entry->sigma) ++k;
                if (k == plan->slots) plan->sigma[plan->slots++] = entry->sigma;
                entry->slot = k;
            }
        }
    }
    return 1;
}

static float shadow_weight(int x, float sigma) {
    float t = (float)x / sigma;
    return expf(-0.5f * t * t);
}

static void shadow_blur_pass(RuneGLLayers *layers, const ShadowPlan *p, Target *out, const Target *in,
                             int mode, float sigma, float sx, float sy, float pad) {
    const RuneGLAPI *gl = layers->gl;
    ShadowStore *store = layers->shadows;
    float kernel[16][4] = {{0}};
    int count = 0;
    if (mode != 2) {
        /* Reduction keeps effective sigma <= 8, including a 64 px blur. */
        sigma = fmaxf(.001f, sigma);
        int radius = (int)ceilf(3 * sigma);
        float sum = 0;
        for (int x = 1; x <= radius; ++x) sum += shadow_weight(x, sigma);
        sum = 1 + 2 * sum;
        kernel[count++][1] = 1 / sum;
        for (int x = 1; x <= radius && count < 16; x += 2) {
            float a = shadow_weight(x, sigma);
            float b = x < radius ? shadow_weight(x + 1, sigma) : 0;
            if (a+b <= 0) continue;
            kernel[count][0] = (float)x + b/(a+b);
            kernel[count++][1] = (a+b) / sum;
        }
        gl->Uniform4fv(store->kernel, count, &kernel[0][0]);
    }
    const float data[] = {
        (float)out->width, (float)out->height, (float)mode, (float)count,
        sx, sy, pad, (float)p->additive,
        p->origin[0] - p->logical[0], p->origin[1] - p->logical[1], p->logical[2], p->logical[3]
    };
    gl->Viewport(0, 0, out->width, out->height);
    gl->Uniform4f(layers->general.target_rect, 0, 0, out->width, out->height);
    gl->Uniform4fv(layers->general.filter_data, 3, data);
    pass(layers, SHADOW_BLUR, out->fbo, in->texture, 0);
    rune_cache_record_pass(layers->cache);
    layers->shadow_stats.blur_passes++;
}

static int shadow_mask(RuneGLLayers *layers, ShadowPlan *p, int slot, const uint64_t *stamp,
                       char *error, size_t capacity) {
    ShadowStore *store = layers->shadows;
    float sigma = p->sigma[slot], pad = ceilf(3*sigma);
    float reduction = fminf(8, fmaxf(1, sigma / 3));
    float w = p->size[0] + 2*pad, h = p->size[1] + 2*pad;
    int rw = (int)fminf((float)layers->max_texture_size, ceilf(w/reduction));
    int rh = (int)fminf((float)layers->max_texture_size, ceilf(h/reduction));
    if (rw <= 0 || rh <= 0) return fail(error, capacity, "Invalid drop shadow size");
    float sx = w / rw, sy = h / rh;
    p->map[slot][0] = pad;
    p->map[slot][1] = 1/sx;
    p->map[slot][2] = 1/sy;
    ShadowMask *oldest = NULL;
    for (size_t i = 0; i < SHADOW_CAPACITY; ++i) {
        ShadowMask *entry = store->cache + i;
        if (stamp && entry->target.texture && entry->target.rendered[0] == stamp[0] &&
            entry->target.rendered[1] == stamp[1] && entry->sigma == sigma &&
            entry->size[0] == p->size[0] && entry->size[1] == p->size[1]) {
            p->mask[slot] = entry;
            entry->last_used = layers->frame;
            entry->batch = store->batch;
            layers->shadow_stats.cache_hits++;
            return 1;
        }
        if (entry->batch == store->batch) continue;
        if (!oldest || !entry->target.texture ||
            (oldest->target.texture && entry->last_used < oldest->last_used)) oldest = entry;
    }
    if (!oldest) return fail(error, capacity, "Drop shadow cache exhausted");
    layers->shadow_stats.cache_misses++;
    oldest->batch = store->batch;
    oldest->last_used = layers->frame;
    oldest->sigma = sigma;
    oldest->size[0] = p->size[0];
    oldest->size[1] = p->size[1];
    p->mask[slot] = oldest;
    Target *a = &store->work[0], *b = &store->work[1];
    if (!ensure_size(layers, &oldest->target, 0, 0, rw, rh, GL_R8, error, capacity) ||
        !ensure_size(layers, a, 0, 0, rw, rh, GL_R8, error, capacity)) return 0;
    if (rw == w && rh == h) {
        shadow_blur_pass(layers, p, a, p->source, 3, sigma, 1, 1, pad);
        shadow_blur_pass(layers, p, &oldest->target, a, 1, sigma, 1, 1, pad);
    } else {
        if (!ensure_size(layers, b, 0, 0, rw, rh, GL_R8, error, capacity)) return 0;
        float kx = sqrtf(fmaxf(.000001f, sigma*sigma - (sx*sx-1)*.25f))/sx;
        float ky = sqrtf(fmaxf(.000001f, sigma*sigma - (sy*sy-1)*.25f))/sy;
        shadow_blur_pass(layers, p, a, p->source, 2, 0, sx, sy, pad);
        shadow_blur_pass(layers, p, b, a, 0, kx, 1, 1, pad);
        shadow_blur_pass(layers, p, &oldest->target, b, 1, ky, 1, 1, pad);
    }
    // GL commands issue immediately in this context. A failed pass must
    // never acquire a reusable signature, including on context loss.
    if (layers->gl->GetError() != GL_NO_ERROR) return fail(error, capacity, "Drop shadow alpha pass failed");
    if (stamp) memcpy(oldest->target.rendered, stamp, sizeof(oldest->target.rendered));
    return 1;
}

static void shadow_reset_samplers(RuneGLLayers *layers) {
    const RuneGLAPI *gl = layers->gl;
    for (int i = 0; i < 4; ++i) {
        gl->ActiveTexture(GL_TEXTURE0 + 2 + i);
        gl->BindTexture(GL_TEXTURE_2D, 0);
        gl->Uniform1i(layers->shadows->sampler[i], 0);
    }
    gl->ActiveTexture(GL_TEXTURE1);
}

/* Bind the largest consecutive painter-order batch that fits four blur
 * samplers. A zero-sigma entry uses the sharp source and consumes no slot. */
static int shadow_bind(RuneGLLayers *layers, const ShadowPlan *p, int first) {
    const RuneGLAPI *gl = layers->gl;
    ShadowStore *s = layers->shadows;
    int slots[4] = {0}, ns = 0, n = 0;
    float color[16][4], geo[16][4] = {{0}}, maps[4][4];
    for (int i = first; i < p->count; ++i) {
        const ShadowEntry *entry = &p->entries[i];
        int local = -1;
        if (entry->slot >= 0) {
            local = 0;
            while (local < ns && slots[local] != entry->slot) ++local;
            if (local == ns) {
                if (ns == 4) break;
                slots[ns++] = entry->slot;
            }
        }
        geo[n][0] = entry->xy[0];
        geo[n][1] = entry->xy[1];
        geo[n][2] = (float)local;
        memcpy(color[n++], entry->color, sizeof entry->color);
    }
    for (int i = 0; i < ns; ++i) {
        memcpy(maps[i], p->map[slots[i]], sizeof maps[i]);
        gl->Uniform1i(s->sampler[i], 2+i);
        gl->ActiveTexture(GL_TEXTURE0 + 2 + i);
        gl->BindTexture(GL_TEXTURE_2D, p->mask[slots[i]]->target.texture);
    }
    if (ns) gl->Uniform4fv(s->map, ns, &maps[0][0]);
    gl->Uniform4fv(s->geo, n, &geo[0][0]);
    gl->Uniform4fv(s->color, n, &color[0][0]);
    gl->Uniform4f(s->meta, p->logical[2], p->logical[3], n, 0);
    const float filter[8] = {0,0,0,0, p->origin[0]-p->logical[0], p->origin[1]-p->logical[1], 0,0};
    gl->Uniform4fv(layers->general.filter_data, 2, filter);
    gl->Uniform4f(layers->general.source_rect, p->source->x, p->source->y, p->source->width, p->source->height);
    return first+n;
}

static int shadow_prepare(RuneGLLayers *layers, Level *child, const float *logical,
                          GLuint *other, char *error, size_t capacity) {
    const RuneGLAPI *gl = layers->gl;
    if (!layers->shadows && !shadow_init(layers)) return fail(error, capacity, "Drop shadow allocation failed");
    ShadowStore *s = layers->shadows;
    ShadowPlan p;
    if (!shadow_read_plan(layers, child, logical, &p)) return fail(error, capacity, "Invalid drop shadow list");
    s->batch++;
    s->last_used = layers->frame;
    const uint64_t *stamp = layers->plans[child->plan_index].pending_shader ? NULL :
                            render_stamp(layers, child->plan_index);
    for (int i = 0; i < p.slots; ++i)
        if (!shadow_mask(layers, &p, i, stamp, error, capacity)) return 0;
    bind_effect(layers, child->primitive, &child->style, 1);
    if (p.slots <= 4) {
        shadow_bind(layers, &p, 0);
        return 1;
    }
    const float *reach = child->style.filter;
    Target parent = layers->levels[layers->depth].target;
    float x0 = fmaxf(parent.x, floorf(logical[0] - reach[0]));
    float y0 = fmaxf(parent.y, floorf(logical[1] - reach[1]));
    float x1 = fminf(parent.x + parent.width, ceilf(logical[0] + logical[2] + reach[2]));
    float y1 = fminf(parent.y + parent.height, ceilf(logical[1] + logical[3] + reach[3]));
    Target *acc = &s->accum;
    if (x1 <= x0 || y1 <= y0) {
        gl->Uniform4f(s->meta, p.logical[2], p.logical[3], 0, 0);
        return 1;
    }
    if (!ensure_size(layers, acc, (int)x0, (int)y0, (int)(x1-x0), (int)(y1-y0),
                     layers->format, error, capacity)) return 0;
    clear_target(layers, *acc, 0,0,0,0);
    gl->Viewport(0, 0, acc->width, acc->height);
    gl->Uniform4f(layers->general.target_rect, acc->x, acc->y, acc->width, acc->height);
    for (int at = 0; at < p.count;) {
        at = shadow_bind(layers, &p, at);
        pass(layers, SHADOW_ACCUM, acc->fbo, child->target.texture, 0);
        shadow_reset_samplers(layers);
        rune_cache_record_pass(layers->cache);
        layers->shadow_stats.accumulation_passes++;
    }
    bind_effect(layers, child->primitive, &child->style, 1);
    gl->Uniform4f(s->meta, p.logical[2], p.logical[3], 0, 1);
    gl->Uniform4f(layers->general.filter_data, acc->x, acc->y, acc->width, acc->height);
    *other = acc->texture;
    return 1;
}
