#include "layers.h"
#include "production_blur.h"
#include "layer_cache.h"

#include <float.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { REF_MAX_LAYER_DEPTH = 8 };  /* RefScene.maxLayerDepth */
enum { SPARE_TARGETS = 512, SPARE_BYTES = 16*1024*1024, RESTING_BYTES = 8*1024*1024 };
enum { BLUR, COMPOSITE, BACKDROP, PRESENT, ADD, COPY, PRESENT_FRAME, CLEAR_FRAME, SCROLL_BLUR, SHADOW_BLUR, SHADOW_ACCUM };

typedef struct {
    GLuint texture, fbo;
    GLenum format;
    int x, y, width, height;
    uint64_t parked_frame;
    uint64_t rendered[2];
    size_t scope;
    int logical_width, logical_height;
} Target;

enum { SHADOW_CAPACITY = 128 };
typedef struct {
    Target target;
    uint64_t last_used, batch;
    float size[2], sigma;
} ShadowMask;
typedef struct {
    ShadowMask cache[SHADOW_CAPACITY];
    Target work[2], accum;
    uint64_t last_used, batch;
    GLint sampler[4], kernel, map, geo, color, meta;
} ShadowStore;

// The capture contains the padded source. The reusable texture contains
// the first (fade-axis) Gaussian pass and needs only cross-axis support.
typedef struct { Target capture, filtered; } ScrollStrip;

typedef struct {
    float clip[4], widths[4], offsets[4], corners[4], hole[4], pose[4];
    RuneGLCachedLayer cache_key;
    int enabled, additive, cached, blend_mode;
    float fade_stops[2];
    /* 0 for the compact rotation path, 1 for a matrix, -1 if singular. */
    int transformed;
    int filter_tag;
    size_t filter_index;
    float filter[40];
    double matrix[9], inverse[9];
} FrameStyle;

typedef struct {
    Target target;
    float primitive[36], rect[4];
    FrameStyle style;
    int ready;
} PoseTarget;

typedef struct { float x0, y0, x1, y1; } Edges;
typedef struct {
    size_t begin, subtree_end, strip;
    float rect[4];
    int hidden, retain, pending_shader;
} LayerPlan;

typedef struct {
    Target target;
    float primitive[36];
    FrameStyle style;
    // Match the production planner's union of visible child geometry.
    Edges edges, limit, frame, window;
    float support;
    int free_to_rotate;
    size_t plan_index;
    size_t uses_this_frame;
} Level;

// Uniform locations are local to a linked program, even when the GLSL
// sources differ only in whether the compositor mode is a constant.
typedef struct {
    GLuint program;
    GLint rect, clip, radii, fade, pose, target_rect, source_rect, inverse_rows;
    GLint frame_style, frame_clip, clip_widths, clip_offsets, clip_corners, hole, fade_stops;
    GLint filter_tag, filter_data, filter_srgb;
} CompositeProgram;

struct RuneGLLayers {
    const RuneGLAPI *gl;
    GLuint program, root_program, vao;
    GLint mode, root_mode, radius, horizontal, bounds, srgb_blend, display_srgb, clear_color;
    CompositeProgram general, pinned;
    const CompositeProgram *bound;
    uint64_t pinned_draws;
    int pinned_enabled, composite_blend_mode;
    const uint32_t *filters;
    const unsigned char *instances;
    size_t filter_count;
    const uint32_t *shaders;
    size_t shader_count;
    GLuint shader_buffer;
    uint32_t shader_block[124];
    size_t shader_stride;
    const void *shader_context;
    RuneShaderImage shader_image;
    float fade_stops_value[2];
    int backdrop_count, pyramid_used, snapshot_used, snapshot_idle_frames;
    const RuneGLBackdrop *backdrops;
    size_t backdrop_records, active_group;
    uint64_t packed_epoch;
    RuneGLBackdropStats backdrop_stats;
    int es, width, height, depth, gamma, checked_layer_format, scratch_used;
    int capture, floating_root, match_surface;
    GLint max_texture_size;
    GLenum format;
    Level *levels;
    PoseTarget *pose, *pose_closing;
    size_t pose_count, pose_ready;
    size_t capacity;
    LayerPlan *plans;
    ScrollStrip *strips;
    size_t strip_count, strip_capacity;
    const uint64_t *content;
    size_t content_count;
    size_t plan_count, plan_capacity, plan_cursor;
    int damage_clip[4];
    uint64_t incoming_plan, kept_plan, plan_hits;
    size_t kept_count, kept_instances;
    int kept_width, kept_height, kept_filter;
    Target parked[SPARE_TARGETS];
    size_t parked_count, used_depth, previous_depth;
    int integrated_spares;
    uint64_t parked_bytes, frame;
    uint64_t scope_allocations;
    int production_frame, kept_production_blur, blur_idle_frames, held_layer_blur, explicit_cache_budget;
    Target blur[2], spare, snapshot, check, scroll_back;
    Target *atlas, *atlas_active;
    size_t atlas_count;
    unsigned scroll_idle;
    RuneGLBlur *production_blur;
    RuneLayerCache *cache;
    ShadowStore *shadows;
    RuneGLDropShadowStats shadow_stats;
};

// Layer plans outlive a draw's borrowed instance buffer. Store the marker
// index so every lookup is relative to the current frame, including frames
// whose COW storage moved without changing the layer geometry.
static const float *plan_marker(const RuneGLLayers *layers, const LayerPlan *plan) {
    return (const float *)(layers->instances + plan->begin * 128);
}

RuneGLLayerBlurStats rune_layers_blur_stats(const RuneGLLayers *layers) {
    return rune_gl_blur_stats(layers ? layers->production_blur : NULL);
}

void rune_layers_frame_plan(RuneGLLayers *layers, uint64_t generation) {
    if (layers) layers->incoming_plan = generation;
}

uint64_t rune_layers_plan_hits(const RuneGLLayers *layers) {
    return layers ? layers->plan_hits : 0;
}

static int fail(char *error, size_t capacity, const char *message) {
    if (error && capacity) snprintf(error, capacity, "%s", message);
    return 0;
}

static void release_target(RuneGLLayers *layers, Target *target) {
    if (!target->texture && !target->fbo) return;
    layers->gl->DeleteFramebuffers(1, &target->fbo);
    layers->gl->DeleteTextures(1, &target->texture);
    *target = (Target){0};
}

static int resize_strips(RuneGLLayers *layers, size_t count) {
    while (layers->strip_count > count) {
        ScrollStrip *strip = &layers->strips[--layers->strip_count];
        release_target(layers, &strip->capture);
        release_target(layers, &strip->filtered);
    }
    if (!count) {
        free(layers->strips);
        layers->strips = NULL;
        layers->strip_capacity = 0;
        return 1;
    }
    if (count > layers->strip_capacity) {
        if (count > SIZE_MAX / sizeof(ScrollStrip)) return 0;
        ScrollStrip *items = realloc(layers->strips, count * sizeof(ScrollStrip));
        if (!items) return 0;
        layers->strips = items;
        layers->strip_capacity = count;
    }
    while (layers->strip_count < count) layers->strips[layers->strip_count++] = (ScrollStrip){0};
    return 1;
}

static int scroll_strip(const FrameStyle *style) {
    if (style->filter_tag != 7 || !(style->filter[28] >= 1 && style->filter[28] <= 4) ||
        style->filter[28] != floorf(style->filter[28])) return 0;
    const float *temp = style->filter + 20;
    const float *cap = style->filter + 24;
    for (int axis = 0; axis != 2; ++axis) {
        if (!(cap[axis] <= temp[axis] && temp[axis] < temp[axis+2] &&
              temp[axis+2] <= cap[axis+2] && cap[axis] >= -1e7f && cap[axis+2] <= 1e7f)) return 0;
        if (cap[axis] != floorf(cap[axis]) || cap[axis+2] != floorf(cap[axis+2]) ||
            temp[axis] != floorf(temp[axis]) || temp[axis+2] != floorf(temp[axis+2])) return 0;
    }
    return 1;
}

static uint64_t target_bytes(Target t) {
    return (uint64_t)t.width * (uint64_t)t.height * (t.format == GL_R8 ? 1 : t.format == GL_RGBA16F ? 8 : 4);
}

static int shadow_init(RuneGLLayers *layers) {
    ShadowStore *s = calloc(1, sizeof *s);
    if (!s) return 0;
    const RuneGLAPI *gl = layers->gl;
    for (int i = 0; i < 4; ++i) {
        char name[] = "uShadow0";
        name[7] = (char)('0' + i);
        s->sampler[i] = gl->GetUniformLocation(layers->program, name);
    }
    s->kernel = gl->GetUniformLocation(layers->program, "uShadowKernel[0]");
    s->map = gl->GetUniformLocation(layers->program, "uShadowMap[0]");
    s->geo = gl->GetUniformLocation(layers->program, "uShadowGeo[0]");
    s->color = gl->GetUniformLocation(layers->program, "uShadowColor[0]");
    s->meta = gl->GetUniformLocation(layers->program, "uShadowMeta");
    layers->shadows = s;
    return 1;
}

RuneGLDropShadowStats rune_layers_drop_shadow_stats(const RuneGLLayers *layers) {
    if (!layers) return (RuneGLDropShadowStats){0};
    RuneGLDropShadowStats out = layers->shadow_stats;
    const ShadowStore *s = layers->shadows;
    if (!s) return out;
    for (int i = 0; i < SHADOW_CAPACITY; ++i) {
        if (s->cache[i].target.texture) {
            out.cache_bytes += target_bytes(s->cache[i].target);
            out.cache_count++;
        }
    }
    out.scratch_bytes = target_bytes(s->work[0]) + target_bytes(s->work[1]) + target_bytes(s->accum);
    return out;
}

static void shadow_prune(RuneGLLayers *layers, int all) {
    ShadowStore *s = layers->shadows;
    if (!s) return;
    uint64_t bytes = 0, budget = (layers->es ? 3u : 8u) * 1024u * 1024u;
    for (int i = 0; i < SHADOW_CAPACITY; ++i) {
        ShadowMask *m = s->cache + i;
        if (all || layers->frame - m->last_used > 8 ||
            !(m->target.rendered[0] | m->target.rendered[1])) release_target(layers, &m->target);
        bytes += target_bytes(m->target);
    }
    while (bytes > budget) {
        ShadowMask *oldest = NULL;
        for (int i = 0; i < SHADOW_CAPACITY; ++i) {
            ShadowMask *m = s->cache + i;
            if (m->target.texture && (!oldest || m->last_used < oldest->last_used)) oldest = m;
        }
        if (!oldest) break;
        bytes -= target_bytes(oldest->target);
        release_target(layers, &oldest->target);
    }
    if (all || layers->frame - s->last_used > 8) {
        release_target(layers, &s->work[0]);
        release_target(layers, &s->work[1]);
        release_target(layers, &s->accum);
        free(s);
        layers->shadows = NULL;
    }
}

static const uint64_t *render_stamp(const RuneGLLayers *layers, size_t scope) {
    if (scope >= layers->content_count || layers->content_count != layers->plan_count) return NULL;
    const uint64_t *pair = layers->content + scope * 2;
    return (pair[0] | pair[1]) != 0 ? pair : NULL;
}

static int reserved(const RuneGLLayers *layers, const Target *t) {
    if (!(t->rendered[0] | t->rendered[1]) || layers->plan_count > 64) return 0;
    const uint64_t *stamp = render_stamp(layers, t->scope);
    return stamp && t->rendered[0] == stamp[0] && t->rendered[1] == stamp[1];
}

static Target take_parked(RuneGLLayers *layers, size_t i) {
    Target t = layers->parked[i];
    layers->parked_bytes -= target_bytes(t);
    layers->parked_count--;
    memmove(layers->parked+i, layers->parked+i+1, (layers->parked_count-i)*sizeof(Target));
    return t;
}

static void trim_parked(RuneGLLayers *layers, uint64_t budget) {
    while (layers->parked_bytes > budget) {
        Target oldest = take_parked(layers, 0);
        release_target(layers, &oldest);
    }
}

static uint64_t spare_bytes(const RuneGLLayers *layers) {
    uint64_t budget = layers->integrated_spares ? 4ull * 1024 * 1024 : SPARE_BYTES;
    return layers->format == GL_RGBA16F ? budget : budget / 2;
}

void rune_layers_integrated_spares(RuneGLLayers *layers, int integrated) {
    layers->integrated_spares = integrated;
    if (!integrated) return;
    while (layers->parked_count > 6) {
        Target oldest = take_parked(layers, 0);
        release_target(layers, &oldest);
    }
    trim_parked(layers, spare_bytes(layers));
}

int rune_layers_trim_spares(RuneGLLayers *layers, int all) {
    size_t before = layers->parked_count;
    uint64_t budget = all ? 0 : (layers->format == GL_RGBA16F ? 2u : 1u) * 1024u * 1024u;
    while (layers->parked_count > (all ? 0u : 4u)) {
        Target oldest = take_parked(layers, 0);
        release_target(layers, &oldest);
    }
    trim_parked(layers, budget);
    return before != layers->parked_count;
}

static void park_target(RuneGLLayers *layers, Target *t) {
    if (!t->fbo) return;
    uint64_t bytes = target_bytes(*t);
    uint64_t limit = spare_bytes(layers);
    if (bytes > limit) {
        release_target(layers, t);
        return;
    }
    if (layers->parked_count >= (layers->integrated_spares ? 6u : SPARE_TARGETS)) {
        Target oldest = take_parked(layers, 0);
        release_target(layers, &oldest);
    }
    trim_parked(layers, limit - bytes);
    t->parked_frame = layers->frame;
    layers->parked[layers->parked_count++] = *t;
    layers->parked_bytes += bytes;
    *t = (Target){0};
}

static void release_root_targets(RuneGLLayers *layers) {
    release_target(layers, &layers->levels[0].target);
    release_target(layers, &layers->blur[0]);
    release_target(layers, &layers->blur[1]);
    release_target(layers, &layers->spare);
    release_target(layers, &layers->snapshot);
    release_target(layers, &layers->check);
    release_target(layers, &layers->scroll_back);
}

void rune_layers_pose_release(RuneGLLayers *layers) {
    if (!layers) return;
    for (size_t i = 0; i < layers->pose_count; ++i) release_target(layers, &layers->pose[i].target);
    free(layers->pose);
    layers->pose = layers->pose_closing = NULL;
    layers->pose_count = layers->pose_ready = 0;
}

int rune_layers_pose_allocate(RuneGLLayers *layers, size_t count) {
    rune_layers_pose_release(layers);
    if (!count) return 1;
    if (count > SIZE_MAX / sizeof(PoseTarget)) return 0;
    layers->pose = calloc(count, sizeof(PoseTarget));
    if (!layers->pose) return 0;
    layers->pose_count = count;
    return 1;
}

int rune_layers_pose_ready(const RuneGLLayers *layers, size_t count) {
    return layers && layers->pose_count == count && layers->pose_ready == count;
}

static void release_targets(RuneGLLayers *layers) {
    rune_layers_pose_release(layers);
    rune_layers_atlas_resize(layers, 0);
    shadow_prune(layers, 1);
    resize_strips(layers, 0);
    for (size_t i = 0; i < layers->capacity; i++) release_target(layers, &layers->levels[i].target);
    release_target(layers, &layers->blur[0]);
    release_target(layers, &layers->blur[1]);
    release_target(layers, &layers->spare);
    release_target(layers, &layers->snapshot);
    release_target(layers, &layers->check);
    release_target(layers, &layers->scroll_back);
    trim_parked(layers, 0);
}

static CompositeProgram composite_program(const RuneGLAPI *gl, GLuint program) {
    CompositeProgram bindings;
    bindings.program = program;
    bindings.rect = gl->GetUniformLocation(program, "uRect");
    bindings.clip = gl->GetUniformLocation(program, "uClip");
    bindings.radii = gl->GetUniformLocation(program, "uRadii");
    bindings.fade = gl->GetUniformLocation(program, "uFade");
    bindings.pose = gl->GetUniformLocation(program, "uPose");
    bindings.filter_tag = gl->GetUniformLocation(program, "uFilterTag");
    bindings.filter_data = gl->GetUniformLocation(program, "uFilter[0]");
    bindings.filter_srgb = gl->GetUniformLocation(program, "uFilterSRGB");
    bindings.inverse_rows = gl->GetUniformLocation(program, "uInverseRows[0]");
    bindings.frame_style = gl->GetUniformLocation(program, "uFrameStyle");
    bindings.frame_clip = gl->GetUniformLocation(program, "uFrameClip");
    bindings.clip_widths = gl->GetUniformLocation(program, "uClipWidths");
    bindings.clip_offsets = gl->GetUniformLocation(program, "uClipOffsets");
    bindings.clip_corners = gl->GetUniformLocation(program, "uClipCorners");
    bindings.hole = gl->GetUniformLocation(program, "uHole");
    bindings.fade_stops = gl->GetUniformLocation(program, "uFadeStops");
    bindings.target_rect = gl->GetUniformLocation(program, "uTargetRect");
    bindings.source_rect = gl->GetUniformLocation(program, "uSourceRect");
    return bindings;
}

void rune_layers_unpin(RuneGLLayers *layers) {
    if (!layers) return;
    if (layers->pinned.program) layers->gl->DeleteProgram(layers->pinned.program);
    layers->pinned.program = 0;
    layers->bound = &layers->general;
    layers->pinned_enabled = 0;
    layers->pinned_draws = 0;
}

int rune_layers_pin(RuneGLLayers *layers, const char *vertex, const char *fragment,
                    char *error, size_t capacity) {
    const RuneGLAPI *gl = layers->gl;
    GLuint program = rune_gl_program(gl, layers->es, vertex, fragment, error, capacity);
    if (!program) return 0;
    CompositeProgram next = composite_program(gl, program);
    GLint source = gl->GetUniformLocation(program, "uSource");
    if (source < 0 || next.source_rect < 0 || next.target_rect < 0 || next.frame_style < 0 ||
        next.frame_clip < 0 || next.pose < 0 || gl->GetUniformLocation(program, "uMode") >= 0) {
        gl->DeleteProgram(program);
        return fail(error, capacity, "Rune pinned layer shader interface mismatch");
    }
    gl->UseProgram(program);
    gl->Uniform1i(source, 0);
    gl->Uniform1i(gl->GetUniformLocation(program, "uBlurred"), 1);
    rune_layers_unpin(layers);
    layers->pinned = next;
    return 1;
}

void rune_layers_enable_pin(RuneGLLayers *layers, int enabled) {
    if (layers) layers->pinned_enabled = enabled && layers->pinned.program;
}

uint64_t rune_layers_pinned_draws(const RuneGLLayers *layers) {
    return layers ? layers->pinned_draws : 0;
}

RuneGLLayers *rune_layers_create(const RuneGLAPI *gl, int es, const char *vertex,
                                 const char *fragment, char *error, size_t capacity) {
    RuneGLLayers *layers = calloc(1, sizeof(*layers));
    if (!layers) {
        fail(error, capacity, "Could not allocate Rune GL compositor");
        return NULL;
    }
    layers->gl = gl;
    layers->es = es;
    layers->format = GL_RGBA16F;
    gl->GetIntegerv(GL_MAX_TEXTURE_SIZE, &layers->max_texture_size);
    layers->capacity = REF_MAX_LAYER_DEPTH + 1;
    layers->levels = calloc(layers->capacity, sizeof(Level));
    if (!layers->levels) {
        fail(error, capacity, "Could not allocate Rune GL layer stack");
        free(layers);
        return NULL;
    }
    layers->program = rune_gl_program(gl, es, vertex, fragment, error, capacity);
    if (!layers->program) {
        free(layers->levels);
        free(layers);
        return NULL;
    }
    layers->cache = rune_cache_create(gl);
    if (!layers->cache) {
        fail(error, capacity, "Could not allocate Rune GL layer cache");
        gl->DeleteProgram(layers->program);
        free(layers->levels);
        free(layers);
        return NULL;
    }
    gl->GenVertexArrays(1, &layers->vao);
    gl->UseProgram(layers->program);
    gl->Uniform1i(gl->GetUniformLocation(layers->program, "uSource"), 0);
    gl->Uniform1i(gl->GetUniformLocation(layers->program, "uBlurred"), 1);
    layers->general = composite_program(gl, layers->program);
    layers->bound = &layers->general;
    layers->root_program = layers->program;
    layers->mode = gl->GetUniformLocation(layers->program, "uMode");
    layers->root_mode = layers->mode;
    layers->radius = gl->GetUniformLocation(layers->program, "uRadius");
    layers->horizontal = gl->GetUniformLocation(layers->program, "uHorizontal");
    layers->bounds = gl->GetUniformLocation(layers->program, "uBounds");
    layers->srgb_blend = gl->GetUniformLocation(layers->program, "uSRGBBlend");
    layers->display_srgb = gl->GetUniformLocation(layers->program, "uDisplaySRGB");
    layers->clear_color = gl->GetUniformLocation(layers->program, "uClearColor");
    return layers;
}

void rune_layers_destroy(RuneGLLayers *layers) {
    if (!layers) return;
    rune_layers_unpin(layers);
    release_targets(layers);
    free(layers->levels);
    free(layers->plans);
    rune_gl_blur_destroy(layers->production_blur);
    rune_cache_destroy(layers->cache);
    if (layers->shader_buffer) layers->gl->DeleteBuffers(1, &layers->shader_buffer);
    layers->gl->DeleteVertexArrays(1, &layers->vao);
    if (layers->root_program != layers->program) layers->gl->DeleteProgram(layers->root_program);
    layers->gl->DeleteProgram(layers->program);
    free(layers);
}

// The optional root program shares the compositor VAO and unit zero. A failed
// compile leaves presentation and the sRGB clear on the working layer program.
int rune_layers_configure_present(RuneGLLayers *layers, const char *vertex, const char *fragment,
                                  char *error, size_t capacity) {
    const RuneGLAPI *gl = layers->gl;
    GLuint program = rune_gl_program(gl, layers->es, vertex, fragment, error, capacity);
    if (!program) return 0;
    GLint source = gl->GetUniformLocation(program, "uSource");
    GLint mode = gl->GetUniformLocation(program, "uMode");
    GLint srgb = gl->GetUniformLocation(program, "uSRGBBlend");
    GLint display = gl->GetUniformLocation(program, "uDisplaySRGB");
    GLint clear = gl->GetUniformLocation(program, "uClearColor");
    if (source < 0 || mode < 0 || srgb < 0 || display < 0 || clear < 0) {
        gl->DeleteProgram(program);
        return fail(error, capacity, "Rune root presentation shader interface mismatch");
    }
    gl->UseProgram(program);
    gl->Uniform1i(source, 0);
    if (layers->root_program != layers->program) gl->DeleteProgram(layers->root_program);
    layers->root_program = program;
    layers->root_mode = mode;
    layers->srgb_blend = srgb;
    layers->display_srgb = display;
    layers->clear_color = clear;
    return 1;
}

int rune_layers_configure_blur(RuneGLLayers *layers, const char *vertex, const char *fragment,
                               char *error, size_t capacity) {
    RuneGLBlur *blur = rune_gl_blur_create(layers->gl, layers->es, vertex, fragment, error, capacity);
    if (!blur) return 0;
    rune_gl_blur_destroy(layers->production_blur);
    layers->production_blur = blur;
    return 1;
}

void rune_layers_fade_stops(RuneGLLayers *layers, float lo, float hi) {
    if (!layers) return;
    layers->fade_stops_value[0] = lo;
    layers->fade_stops_value[1] = hi;
}

int rune_layers_additive(const RuneGLLayers *layers) {
    return layers->levels[layers->depth].style.additive;
}

void rune_layers_cache_budget(RuneGLLayers *layers, uint64_t bytes) {
    layers->explicit_cache_budget = 1;
    rune_cache_budget(layers->cache, bytes);
}
// Preserve recently reused layer targets during sustained animation. A full
// rest is more aggressive and discards the entire spare pool.
void rune_layers_trim_unused(RuneGLLayers *layers) {
    if (!layers) return;
    rune_cache_trim_unused(layers->cache, 4);
    shadow_prune(layers, 0);
    uint64_t bytes = (layers->format == GL_RGBA16F ? 2u : 1u) * 1024u * 1024u;
    for (size_t i = layers->parked_count; i-- > 0;) {
        Target target = layers->parked[i];
        if (layers->frame - target.parked_frame >= 120 || target_bytes(target) > bytes) {
            target = take_parked(layers, i);
            release_target(layers, &target);
        }
    }
    rune_layers_trim_spares(layers, 0);
    if (!layers->scratch_used) {
        release_target(layers, &layers->blur[0]);
        release_target(layers, &layers->blur[1]);
        release_target(layers, &layers->spare);
        rune_gl_blur_drop_scratch(layers->production_blur);
    }
    if (!layers->snapshot_used) release_target(layers, &layers->snapshot);
    if (!layers->pyramid_used) rune_gl_blur_drop_pyramid(layers->production_blur);
}

void rune_layers_window_rest(RuneGLLayers *layers, int all) {
    rune_layers_atlas_resize(layers, 0);
    rune_cache_rest(layers->cache);
    shadow_prune(layers, all);
    trim_parked(layers, 0);
    if (all) {
        resize_strips(layers, 0);
        for (size_t i = 0; i < layers->capacity; ++i) release_target(layers, &layers->levels[i].target);
        layers->used_depth = layers->previous_depth = 0;
    }
    if (all || !layers->scratch_used) {
        release_target(layers, &layers->blur[0]);
        release_target(layers, &layers->blur[1]);
        release_target(layers, &layers->spare);
        rune_gl_blur_drop_scratch(layers->production_blur);
    }
    if (all || !layers->snapshot_used) release_target(layers, &layers->snapshot);
    if (all || !layers->pyramid_used) rune_gl_blur_drop_pyramid(layers->production_blur);
}

void rune_layers_cache_remove(RuneGLLayers *layers, RuneGLCachedLayer layer) {
    rune_cache_remove(layers->cache, layer);
}

void rune_layers_content(RuneGLLayers *layers, const uint64_t *pairs, size_t count) {
    if (!layers) return;
    layers->content = pairs;
    layers->content_count = pairs && count <= SIZE_MAX/2 ? count : 0;
}

void rune_layers_cache_clear(RuneGLLayers *layers) {
    for (size_t i = 0; i < layers->atlas_count; ++i)
        layers->atlas[i].rendered[0] = layers->atlas[i].rendered[1] = 0;
    shadow_prune(layers, 1);
    rune_cache_clear(layers->cache);
    for (size_t i = 0; i < layers->strip_count; ++i)
        memset(layers->strips[i].filtered.rendered, 0, sizeof(layers->strips[i].filtered.rendered));
    for (size_t i = 1; i < layers->capacity; ++i)
        layers->levels[i].target.rendered[0] = layers->levels[i].target.rendered[1] = 0;
    for (size_t i = 0; i < layers->parked_count; ++i)
        layers->parked[i].rendered[0] = layers->parked[i].rendered[1] = 0;
}
void rune_layers_release_damage_copy(RuneGLLayers *layers) {
    if (layers) {
        release_target(layers, &layers->check);
        release_target(layers, &layers->scroll_back);
    }
    if (layers && layers->capacity) release_target(layers, &layers->levels[0].target);
}

RuneGLAllocation rune_layers_pinned_backdrops(const RuneGLLayers *layers) {
    RuneGLResources out = {0};
    if (!layers) return out.pyramid;
    if (layers->pyramid_used) rune_gl_blur_resources(layers->production_blur, &out);
    RuneGLAllocation active = out.pyramid;
    if (layers->snapshot_used) rune_gl_add_resource(&active, target_bytes(layers->snapshot));
    return active;
}

void rune_layers_resources(const RuneGLLayers *layers, RuneGLResources *out) {
    RuneGLLayerCacheStats cache = rune_cache_stats(layers->cache);
    for (size_t i = 0; i < layers->pose_count; ++i)
        rune_gl_add_resource(&out->live, target_bytes(layers->pose[i].target));
    for (size_t i = 0; i < layers->atlas_count; ++i)
        rune_gl_add_resource(i < 2 ? &out->blur : &out->live, target_bytes(layers->atlas[i]));
    out->retained.bytes = cache.bytes;
    out->retained.count = cache.count > UINT32_MAX ? UINT32_MAX : (uint32_t)cache.count;
    out->spare.bytes = layers->parked_bytes;
    out->spare.count = (uint32_t)layers->parked_count;
    // Level zero is the retained root backing reused by partial redraws.
    if (layers->capacity) rune_gl_add_resource(&out->damage, target_bytes(layers->levels[0].target));
    rune_gl_add_resource(&out->damage, target_bytes(layers->check));
    rune_gl_add_resource(&out->damage, target_bytes(layers->scroll_back));
    for (size_t i = 1; i < layers->capacity; ++i)
        rune_gl_add_resource(&out->live, target_bytes(layers->levels[i].target));
    for (size_t i = 0; i < layers->strip_count; ++i) {
        rune_gl_add_resource(&out->live, target_bytes(layers->strips[i].capture));
        rune_gl_add_resource(&out->live, target_bytes(layers->strips[i].filtered));
    }
    rune_gl_add_resource(&out->shader, target_bytes(layers->spare));
    if (layers->shader_buffer) rune_gl_add_resource(&out->shader, sizeof(layers->shader_block));
    rune_gl_add_resource(&out->backdrop, target_bytes(layers->snapshot));
    rune_gl_add_resource(&out->blur, target_bytes(layers->blur[0]));
    rune_gl_add_resource(&out->blur, target_bytes(layers->blur[1]));
    if (layers->shadows) {
        const ShadowStore *s = layers->shadows;
        for (int i = 0; i < SHADOW_CAPACITY; ++i) rune_gl_add_resource(&out->blur, target_bytes(s->cache[i].target));
        rune_gl_add_resource(&out->blur, target_bytes(s->work[0]));
        rune_gl_add_resource(&out->blur, target_bytes(s->work[1]));
        rune_gl_add_resource(&out->blur, target_bytes(s->accum));
    }
    rune_gl_blur_resources(layers->production_blur, out);
}

RuneGLLayerStorage rune_layers_storage(const RuneGLLayers *layers) {
    uint64_t filters = rune_gl_blur_bytes(layers->production_blur) +
                       target_bytes(layers->blur[0]) + target_bytes(layers->blur[1]);
    for (size_t i = 0; i < layers->strip_count; ++i)
        filters += target_bytes(layers->strips[i].capture) + target_bytes(layers->strips[i].filtered);
    for (size_t i = 0; i < layers->atlas_count; ++i) filters += target_bytes(layers->atlas[i]);
    RuneGLDropShadowStats shadows = rune_layers_drop_shadow_stats(layers);
    filters += shadows.cache_bytes + shadows.scratch_bytes;
    uint64_t bytes = filters + rune_cache_stats(layers->cache).bytes + layers->parked_bytes +
                     target_bytes(layers->spare) + target_bytes(layers->snapshot);
    for (size_t i = 1; i < layers->capacity; ++i) bytes += target_bytes(layers->levels[i].target);
    return (RuneGLLayerStorage){layers->plan_capacity, bytes, filters};
}

RuneGLLayerCacheStats rune_layers_cache_stats(RuneGLLayers *layers) {
    RuneGLLayerCacheStats stats = rune_cache_stats(layers->cache);
    stats.active_count = stats.count;
    stats.active_bytes = stats.bytes;
    stats.target_allocations += layers->scope_allocations;
    for (size_t i = 0; i < layers->atlas_count; ++i) {
        stats.active_bytes += target_bytes(layers->atlas[i]);
        if (i >= 2 && layers->atlas[i].texture) stats.active_count++;
    }
    if (layers->shadows) {
        RuneGLDropShadowStats shadows = rune_layers_drop_shadow_stats(layers);
        stats.active_count += shadows.cache_count;
        stats.active_bytes += shadows.cache_bytes + shadows.scratch_bytes;
        for (int i = 0; i < 2; ++i) if (layers->shadows->work[i].texture) stats.active_count++;
        if (layers->shadows->accum.texture) stats.active_count++;
    }
    for (size_t i = 0; i < layers->strip_count; ++i) {
        const ScrollStrip *strip = &layers->strips[i];
        if (strip->filtered.texture) stats.active_count++;
        stats.active_bytes += target_bytes(strip->capture) + target_bytes(strip->filtered);
    }
    // A depth slot owns at most one target, even if several sibling scopes
    // reused it. Retained textures have already left these slots on adoption.
    if (layers->production_frame) {
        for (size_t i = 1; i <= layers->used_depth; i++) {
            Target t = layers->levels[i].target;
            if (t.texture) {
                stats.active_count++;
                stats.active_bytes += target_bytes(t);
            }
        }
    }
    return stats;
}
int rune_layers_cache_contains(RuneGLLayers *layers, RuneGLCachedLayer id) {
    return rune_cache_contains(layers->cache, id);
}

size_t rune_layers_cache_entries(RuneGLLayers *layers, RuneGLCachedLayer *out, size_t capacity) {
    return rune_cache_entries(layers->cache, out, capacity);
}
RuneGLLayerLimits rune_layers_limits(const RuneGLLayers *layers) {
    return (RuneGLLayerLimits){rune_cache_budget_bytes(layers->cache),
        (uint32_t)(layers->max_texture_size < 4096 ? layers->max_texture_size : 4096),
        layers->format == GL_RGBA16F ? 8u : 4u};
}

size_t rune_layers_cache_textures(const RuneGLLayers *layers, RuneGLCachedTexture *out, size_t capacity) {
    return rune_cache_textures(layers->cache, out, capacity);
}

size_t rune_layers_program_count(const RuneGLLayers *layers) {
    if (!layers) return 0;
    // The root falls back to the general compositor until its own link succeeds.
    return (layers->program != 0) + (layers->root_program && layers->root_program != layers->program)
        + (layers->pinned.program != 0) + (layers->production_blur != NULL);
}

size_t rune_layers_cpu_bytes(const RuneGLLayers *layers) {
    if (!layers) return 0;
    return sizeof(*layers) + layers->capacity * sizeof(*layers->levels)
        + layers->pose_count * sizeof(*layers->pose)
        + layers->strip_capacity * sizeof(*layers->strips)
        + layers->plan_capacity * sizeof(*layers->plans)
        + layers->atlas_count * sizeof(*layers->atlas);
}

void rune_layers_cache_begin(RuneGLLayers *layers, const RuneGLTileJob *jobs, size_t count) {
    layers->frame++;
    // Also runs for kept plans and pose submissions. Do not apply the
    // aggressive idle byte budget while an animation is still advancing.
    if (layers->parked_count && !(layers->frame & 15)) {
        while (layers->integrated_spares && layers->parked_count > 4 &&
               layers->frame - layers->parked[0].parked_frame >= 16) {
            Target excess = take_parked(layers, 0);
            release_target(layers, &excess);
        }
        for (size_t i = layers->parked_count; i-- > 0;) {
            if (layers->frame - layers->parked[i].parked_frame >= 120) {
                Target expired = take_parked(layers, i);
                release_target(layers, &expired);
            }
        }
    }
    shadow_prune(layers, 0);
    rune_cache_begin(layers->cache);
    rune_cache_reserve_tiles(layers->cache, jobs, count, layers->format);
    for (size_t i = 0; i < layers->plan_count;) {
        const LayerPlan *plan = &layers->plans[i];
        const float *p = plan_marker(layers, plan);
        // Only protect textures the painter will sample. Hidden subtrees and
        // the children of a hit must remain eligible for LRU eviction.
        if (plan->hidden || (p[19] >= 0.5f && p[19] < 1.5f && rune_cache_pin(layers->cache, rune_cache_key(p)))) {
            i = plan->subtree_end;
        } else {
            i++;
        }
    }
}

void rune_layers_target_geometry(const RuneGLLayers *layers, int *x, int *y, int *width, int *height) {
    const Target *t = layers->atlas_active ? layers->atlas_active : &layers->levels[layers->depth].target;
    *x = t->x;
    *y = t->y;
    *width = t->width;
    *height = t->height;
}

static GLenum allocate_target(RuneGLLayers *layers, Target *target, int w, int h, GLenum format) {
    const RuneGLAPI *gl = layers->gl;
    target->format = format;
    target->width = w;
    target->height = h;
    gl->GenTextures(1, &target->texture);
    gl->BindTexture(GL_TEXTURE_2D, target->texture);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    gl->TexImage2D(GL_TEXTURE_2D, 0, (GLint)format, w, h,
                   0, format == GL_R8 ? GL_RED : GL_RGBA, format == GL_RGBA16F ? GL_HALF_FLOAT : GL_UNSIGNED_BYTE, NULL);
    gl->GenFramebuffers(1, &target->fbo);
    gl->BindFramebuffer(GL_FRAMEBUFFER, target->fbo);
    gl->FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, target->texture, 0);
    return gl->CheckFramebufferStatus(GL_FRAMEBUFFER);
}

static int ensure_size(RuneGLLayers *layers, Target *target, int x, int y, int w, int h, GLenum format,
                       char *error, size_t capacity) {
    if (target->width != w || target->height != h || target->format != format) {
        park_target(layers, target);
        for (size_t i = layers->parked_count; i > 0; i--) {
            if (reserved(layers, &layers->parked[i-1])) continue;
            if (layers->parked[i-1].width == w && layers->parked[i-1].height == h && layers->parked[i-1].format == format) {
                *target = take_parked(layers, i-1);
                break;
            }
        }
    }
    target->rendered[0] = target->rendered[1] = 0;
    target->x = x;
    target->y = y;
    if (target->fbo) return 1;
    GLenum previous = layers->gl->GetError();
    if (previous != GL_NO_ERROR) {
        if (error && capacity) snprintf(error, capacity, "GL error 0x%x before framebuffer allocation", previous);
        return 0;
    }
    GLenum status = allocate_target(layers, target, w, h, format);
    if (status == GL_FRAMEBUFFER_COMPLETE) {
        size_t next = (size_t)layers->depth + 1;
        if (layers->production_frame && next < layers->capacity && target == &layers->levels[next].target) {
            layers->scope_allocations++;
        }
        return 1;
    }
    GLenum allocation_error = layers->gl->GetError();
    release_target(layers, target);
    if (error && capacity) snprintf(error, capacity, "GL framebuffer %dx%d incomplete (0x%x; GL error 0x%x)",
                                    w, h, status, allocation_error);
    return 0;
}

static int ensure_target(RuneGLLayers *layers, Target *target, char *error, size_t capacity) {
    return ensure_size(layers, target, 0, 0, layers->width, layers->height, layers->format, error, capacity);
}

static void clear_target(RuneGLLayers *layers, Target target, float r, float g, float b, float a) {
    layers->gl->BindFramebuffer(GL_FRAMEBUFFER, target.fbo);
    rune_gl_note_render_pass(layers->gl);
    layers->gl->ClearColor(r, g, b, a);
    layers->gl->Clear(GL_COLOR_BUFFER_BIT);
}

#include "blur_atlas_targets.inc"

static void pass(RuneGLLayers *layers, int mode, GLuint dst, GLuint src, GLuint other);

int rune_layers_floating_root(const RuneGLLayers *layers) {
    return layers && layers->floating_root;
}

void rune_layers_capture(RuneGLLayers *layers, int active, int floating, int straight) {
    /* Values 0 and 1 of uDisplaySRGB remain the regular display modes. */
    layers->capture = active ? (straight ? 3 : 2) : 0;
    layers->floating_root = active && floating;
}

/* Color textures sample back in the working space. In linear SDR the
 * attachment encodes storage and decoding happens in the sampler. */
static int select_layer_format(RuneGLLayers *layers, int srgb_blend, int production) {
    const int high = !production || !layers->match_surface || layers->floating_root;
    if (high && layers->es && !layers->checked_layer_format) {
        /* Optional on ES 3. A host may call us before binding its drawable. */
        const RuneGLAPI *gl = layers->gl;
        GLint read, draw, bound;
        gl->GetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &read);
        gl->GetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &draw);
        gl->GetIntegerv(0x8069 /* GL_TEXTURE_BINDING_2D */, &bound);
        Target probe = {0};
        GLenum status = allocate_target(layers, &probe, 1, 1, GL_RGBA16F);
        layers->checked_layer_format = status == GL_FRAMEBUFFER_COMPLETE ? 1 : -1;
        if (status != GL_FRAMEBUFFER_COMPLETE) gl->GetError();
        release_target(layers, &probe);
        gl->BindFramebuffer(GL_READ_FRAMEBUFFER, (GLuint)read);
        gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)draw);
        gl->BindTexture(GL_TEXTURE_2D, (GLuint)bound);
    }
    GLenum format = high && layers->checked_layer_format >= 0 ? GL_RGBA16F
        : (production && !srgb_blend ? GL_SRGB8_ALPHA8 : GL_RGBA8);
    if (layers->format == format) return 0;

    /* No old-format target can be claimed after a change in storage or
     * transfer, including a transient change between consecutive paints. */
    release_targets(layers);
    layers->used_depth = layers->previous_depth = 0;
    rune_gl_blur_rest(layers->production_blur);
    rune_cache_clear(layers->cache);
    layers->format = format;
    if (!layers->explicit_cache_budget) {
        rune_cache_budget(layers->cache, (format == GL_RGBA16F ? 32u : 16u) * 1024u * 1024u);
    }
    return 1;
}

int rune_layers_prepare_format(RuneGLLayers *layers, int srgb_blend, int match_surface) {
    layers->match_surface = match_surface;
    return select_layer_format(layers, srgb_blend, 1);
}

int rune_layers_frame(RuneGLLayers *layers, int width, int height, int srgb_blend, int production,
                      char *error, size_t capacity) {
    if (width <= 0 || height <= 0) return fail(error, capacity, "Empty Rune GL drawable");
    if (layers->width != width || layers->height != height) {
        release_root_targets(layers);
        layers->width = width;
        layers->height = height;
    }
    layers->depth = 0;
    layers->backdrop_count = 0;
    layers->snapshot_used = 0;
    layers->active_group = SIZE_MAX;
    layers->backdrop_stats = (RuneGLBackdropStats){0};
    layers->plan_count = layers->plan_cursor = 0;
    layers->used_depth = 0;
    layers->scratch_used = 0;
    layers->kept_production_blur = layers->backdrop_records > 0;
    layers->production_frame = production;
    if ((!production || !layers->filter_count) && layers->strip_count) resize_strips(layers, 0);
    layers->gamma = srgb_blend;
    select_layer_format(layers, srgb_blend, production);
    // Metal's production window stores every blend into an 8-bit attachment.
    // Linear-space blending uses an sRGB attachment to encode the stored RGB.
    GLenum root_format = production ? (srgb_blend ? GL_RGBA8 : GL_SRGB8_ALPHA8) : layers->format;
    if (layers->floating_root) {
        if (layers->format != GL_RGBA16F) return fail(error, capacity, "RGBA16F capture requires a floating color attachment");
        root_format = GL_RGBA16F;
    }
    if (!ensure_size(layers, &layers->levels[0].target, 0, 0, width, height, root_format, error, capacity)) return 0;
    layers->gl->Viewport(0, 0, width, height);
    if (!layers->es && root_format == GL_SRGB8_ALPHA8) layers->gl->Enable(GL_FRAMEBUFFER_SRGB);
    return 1;
}

/* Copy before any intervening effect/backdrop can sample the target. Blending
 * just the final presentation over the previous output would lose both
 * backdrop samples and the order of non-source-over layer operations. */
void rune_layers_load_root(RuneGLLayers *layers, GLuint source) {
    const RuneGLAPI *gl = layers->gl;
    GLuint destination = layers->levels[0].target.fbo;
    int w = layers->width, h = layers->height;
    gl->BindFramebuffer(GL_READ_FRAMEBUFFER, source);
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, destination);
    gl->BlitFramebuffer(0, 0, w, h, 0, 0, w, h, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    gl->BindFramebuffer(GL_FRAMEBUFFER, destination);
}

#include "scroll_blit.inc"

RuneGLPassTarget rune_layers_check_root(const RuneGLLayers *layers) {
    Target root = layers->levels[0].target;
    return (RuneGLPassTarget){root.texture, root.fbo, root.width, root.height};
}

// The ordinary full-frame encoder can replace its color target during a
// backdrop pass. Swap complete targets and restore the retained backing
// before presentation, even if the verification pass fails partway through.
static void exchange_check_root(RuneGLLayers *layers) {
    Target t = layers->levels[0].target;
    layers->levels[0].target = layers->check;
    layers->check = t;
}

int rune_layers_begin_check(RuneGLLayers *layers) {
    Target root = layers->levels[0].target;
    if (!ensure_size(layers, &layers->check, 0, 0, root.width, root.height, root.format, NULL, 0)) return 0;
    exchange_check_root(layers);
    return 1;
}

void rune_layers_end_check(RuneGLLayers *layers) {
    exchange_check_root(layers);
}

// GLES can use different sRGB conversion paths for Clear on a whole
// target and on a scissored rectangle. Centre the requested linear value
// in its intended sRGB byte bin before the driver rounds it, so translucent
// edges blend against identical bytes in full and partial renders.
static float stable_srgb_clear(float c) {
    if (c <= 0.0f || c >= 1.0f) return c;
    float v = c <= 0.0031308f ? c * 12.92f : 1.055f * powf(c, 1.0f / 2.4f) - 0.055f;
    float byte = floorf(v * 255.0f + 0.5f) / 255.0f;
    return byte <= 0.04045f ? byte / 12.92f : powf((byte + 0.055f) / 1.055f, 2.4f);
}

void rune_layers_clear_root(RuneGLLayers *layers, const float *clear, GLuint atlas) {
    float a = fmaxf(0, fminf(clear[3], 1));
    float r = clear[0]*a, g = clear[1]*a, b = clear[2]*a;
    const RuneGLAPI *gl = layers->gl;
    if (!layers->es && layers->levels[0].target.format == GL_SRGB8_ALPHA8 &&
        ((r > 0 && r < 1) || (g > 0 && g < 1) || (b > 0 && b < 1))) {
        // Desktop clear operations can bypass the attachment's sRGB conversion.
        // Draw its linear clear color with the same conversion as every UI fragment.
        gl->UseProgram(layers->root_program);
        gl->BindVertexArray(layers->vao);
        gl->Uniform4f(layers->clear_color, r, g, b, a);
        pass(layers, CLEAR_FRAME, layers->levels[0].target.fbo, atlas, 0);
    } else {
        if (layers->es && layers->levels[0].target.format == GL_SRGB8_ALPHA8) {
            r = stable_srgb_clear(r);
            g = stable_srgb_clear(g);
            b = stable_srgb_clear(b);
        }
        clear_target(layers, layers->levels[0].target, r, g, b, a);
    }
}

// Both texture units are rebound on every pass. Leaving a destination texture
// on an inactive shader branch can still create a framebuffer feedback loop.
/* Blend factors match BlendMode::blend_premul_f32. Inner group
 * accumulation is independent of the parent composite blend mode. */
static void composite_blend(const RuneGLAPI *gl, int mode, int additive) {
    GLenum rgb_src = GL_ONE, rgb_dst = GL_ONE_MINUS_SRC_ALPHA;
    GLenum alpha_src = GL_ONE, alpha_dst = GL_ONE_MINUS_SRC_ALPHA;
    GLenum equation = GL_FUNC_ADD;
    switch (mode) {
        case 1: rgb_dst = alpha_dst = GL_ONE; break;
        case 2: rgb_src = GL_DST_COLOR; break;
        case 3: rgb_dst = GL_ONE_MINUS_SRC_COLOR; break;
        case 4: equation = GL_MIN; break;
        case 5: equation = GL_MAX; break;
        case 6: rgb_src = alpha_src = GL_ONE_MINUS_DST_ALPHA; rgb_dst = alpha_dst = GL_ONE; break;
        case 7: rgb_src = GL_DST_ALPHA; alpha_src = GL_ZERO; alpha_dst = GL_ONE; break;
        case 8: rgb_src = alpha_src = GL_ZERO; break;
        case 9: rgb_src = alpha_src = GL_ONE_MINUS_DST_ALPHA; break;
        case 10: rgb_src = alpha_src = GL_DST_ALPHA; rgb_dst = alpha_dst = GL_ZERO; break;
        case 11: rgb_src = alpha_src = GL_ZERO; rgb_dst = alpha_dst = GL_SRC_ALPHA; break;
        default: if (additive) rgb_dst = alpha_dst = GL_ONE; break;
    }
    gl->BlendEquationSeparate(equation, GL_FUNC_ADD);
    gl->BlendFuncSeparate(rgb_src, rgb_dst, alpha_src, alpha_dst);
}

static void pass(RuneGLLayers *layers, int mode, GLuint dst, GLuint src, GLuint other) {
    const RuneGLAPI *gl = layers->gl;
    gl->BindFramebuffer(GL_FRAMEBUFFER, dst);
    gl->ActiveTexture(GL_TEXTURE0);
    gl->BindTexture(GL_TEXTURE_2D, src);
    gl->ActiveTexture(GL_TEXTURE1);
    gl->BindTexture(GL_TEXTURE_2D, other ? other : src);
    int root = mode == PRESENT || mode == PRESENT_FRAME || mode == CLEAR_FRAME;
    if (mode == COMPOSITE && layers->bound == &layers->pinned) {
        layers->pinned_draws++;
    } else {
        gl->Uniform1i(root ? layers->root_mode : layers->mode, mode);
    }
    if (mode == SHADOW_ACCUM) {
        gl->Enable(GL_BLEND);
        composite_blend(gl, 0, 0);
    } else if (mode == COMPOSITE) {
        gl->Enable(GL_BLEND);
        composite_blend(gl, layers->composite_blend_mode, rune_layers_additive(layers));
    } else {
        gl->Disable(GL_BLEND);
    }
    rune_gl_note_render_pass(gl);
    rune_gl_note_draw(gl);
    gl->DrawArrays(GL_TRIANGLES, 0, 3);
    if (mode == COMPOSITE) gl->BlendEquation(GL_FUNC_ADD);
}

static int blur_target(RuneGLLayers *layers, GLuint source, const float *rect, float radius,
                       GLuint *result, char *error, size_t capacity) {
    const RuneGLAPI *gl = layers->gl;
    *result = source;
    if (radius < 0.5f) return 1;
    layers->scratch_used = 1;
    int r = (int)fminf(24, floorf(radius + 0.5f));
    // Keep coordinates in floating point until they have been clipped to the drawable.
    float x0 = fmaxf(0, floorf(rect[0]) - r);
    float y0 = fmaxf(0, floorf(rect[1]) - r);
    float x1 = fminf(layers->width - 1, ceilf(rect[0] + rect[2]) + r);
    float y1 = fminf(layers->height - 1, ceilf(rect[1] + rect[3]) + r);
    if (x0 > x1 || y0 > y1) return 1;
    for (int i = 0; i < 2; i++) {
        if (!ensure_target(layers, &layers->blur[i], error, capacity)) return 0;
    }
    gl->Uniform4f(layers->bounds, x0, layers->height - 1 - y1, x1, layers->height - 1 - y0);
    gl->Uniform1i(layers->radius, r);
    // Two horizontal/vertical box-filter iterations match the scalar reference.
    for (int i = 0; i < 4; i++) {
        Target dst = layers->blur[i % 2];
        // Passes 0 and 3 preserve the sharp image outside the filter bounds.
        // The intermediate passes only read and write pixels inside the bounds.
        if (i == 1) {
            gl->Scissor((int)x0, layers->height - 1 - (int)y1, (int)(x1 - x0 + 1), (int)(y1 - y0 + 1));
            gl->Enable(GL_SCISSOR_TEST);
        } else if (i == 3) {
            gl->Disable(GL_SCISSOR_TEST);
        }
        gl->Uniform1i(layers->horizontal, i % 2 == 0);
        pass(layers, BLUR, dst.fbo, source, 0);
        source = dst.texture;
    }
    *result = source;
    return 1;
}

static void bind_effect(RuneGLLayers *layers, const float *p, const FrameStyle *style, int composite) {
    const RuneGLAPI *gl = layers->gl;
    // Scroll strips first use SCROLL_BLUR. Keep that multipass path,
    // backdrops and reference-scene effects on the general shader.
    const CompositeProgram *program = composite && style->enabled && layers->pinned_enabled && style->filter_tag != 7 && style->filter_tag != 8
        ? &layers->pinned : &layers->general;
    layers->bound = program;
    Target dst = layers->levels[layers->depth].target;
    gl->UseProgram(program->program);
    gl->BindVertexArray(layers->vao);
    gl->Viewport(0, 0, dst.width, dst.height);
    gl->Disable(GL_SCISSOR_TEST);
    gl->Uniform4fv(program->rect, 1, p);
    gl->Uniform4fv(program->radii, 1, p + 4);
    gl->Uniform4fv(program->clip, 1, p + 24);
    gl->Uniform4fv(program->fade, 1, p + 28);
    gl->Uniform1i(program->frame_style, style->enabled + style->additive);
    layers->composite_blend_mode = style->blend_mode;
    gl->Uniform1i(program->filter_tag, style->filter_tag);
    if (style->filter_tag) {
        gl->Uniform1i(program->filter_srgb, layers->gamma);
        gl->Uniform4fv(program->filter_data, 10, style->filter);
    }
    if (program->inverse_rows >= 0) {
        float rows[12] = {0};
        rows[3] = (float)style->transformed;
        if (style->transformed > 0) {
            for (int row = 0; row < 3; ++row)
                for (int column = 0; column < 3; ++column)
                    rows[row*4+column] = (float)style->inverse[row*3+column];
        }
        gl->Uniform4fv(program->inverse_rows, 3, rows);
    }
    gl->Uniform4f(program->target_rect, dst.x, dst.y, dst.width, dst.height);
    gl->Uniform4f(program->source_rect, dst.x, dst.y, dst.width, dst.height);
    if (style->enabled) {
        gl->Uniform4fv(program->frame_clip, 1, style->clip);
        gl->Uniform4fv(program->clip_widths, 1, style->widths);
        gl->Uniform4fv(program->clip_offsets, 1, style->offsets);
        gl->Uniform4fv(program->clip_corners, 1, style->corners);
        gl->Uniform4fv(program->hole, 1, style->hole);
        gl->Uniform4fv(program->pose, 1, style->pose);
        if (program->fade_stops >= 0) {
            gl->Uniform2f(program->fade_stops, style->fade_stops[0], style->fade_stops[1]);
        }
    } else {
        gl->Uniform4f(program->pose, p[32], p[33], p[34], p[16]);
    }
}

// Decode the production ABI once per marker using C11 on every host.
static float half_float(uint32_t bits) {
    int exponent = (int)((bits >> 10) & 31);
    int mantissa = (int)(bits & 1023);
    float value = exponent == 0 ? ldexpf((float)mantissa, -24)
                                : ldexpf((float)(1024 + mantissa), exponent - 25);
    return bits & 32768 ? -value : value;
}

/* Invert in double precision before uploading. In particular, perspective
 * terms often combine a small angle with a large device-pixel translation. */
static void unpack_matrix(FrameStyle *style, const float *p, float tag) {
    if (tag != 3 && tag != 5) return;
    style->transformed = -1;
    style->pose[2] = 0;
    const double a = p[12], b = p[13], c = p[20], d = p[14], e = p[15], f = p[21];
    const double g = tag == 5 ? p[8] : 0, h = tag == 5 ? p[9] : 0, i = tag == 5 ? p[10] : 1;
    const double matrix[9] = {a,b,c,d,e,f,g,h,i};
    memcpy(style->matrix, matrix, sizeof(matrix));
    const double adj[9] = {e*i-f*h, c*h-b*i, b*f-c*e, f*g-d*i, a*i-c*g, c*d-a*f,
                           d*h-e*g, b*g-a*h, a*e-b*d};
    const double det = a*adj[0] + b*adj[3] + c*adj[6];
    const double scale = tag == 3 ? a*a+b*b+d*d+e*e : fabs(a*adj[0])+fabs(b*adj[3])+fabs(c*adj[6]);
    if (!isfinite(det) || !isfinite(scale) || fabs(det) <= 1e-12 * fmax(1, scale)) return;
    for (int n = 0; n < 9; ++n) {
        style->inverse[n] = adj[n] / det;
        if (!isfinite((float)style->inverse[n])) return;
    }
    style->transformed = 1;
}

void rune_layers_backdrops(RuneGLLayers *layers, const RuneGLBackdrop *records, size_t count) {
    layers->backdrops = records;
    layers->backdrop_records = records && count <= SIZE_MAX / sizeof(*records) ? count : 0;
}

RuneGLBackdropStats rune_layers_backdrop_stats(const RuneGLLayers *layers) {
    RuneGLBackdropStats result = layers->backdrop_stats;
    result.epoch = layers->packed_epoch == rune_gl_blur_epoch(layers->production_blur)
        ? layers->packed_epoch : 0;
    return result;
}

static const RuneGLBackdrop *packed_backdrop(const RuneGLLayers *layers, const void *instance) {
    if (!layers->backdrop_records || !instance || !layers->instances || layers->depth) return NULL;
    size_t index = ((const unsigned char *)instance - layers->instances) / 128;
    size_t lo = 0, hi = layers->backdrop_records;
    while (lo < hi) {
        size_t i = lo + (hi - lo) / 2;
        const RuneGLBackdrop *record = layers->backdrops + i;
        if (record->at < index) lo = i + 1;
        else if (record->at > index) hi = i;
        else {
            if (record->group_first > i || i - record->group_first >= record->group_count ||
                record->group_count > layers->backdrop_records - record->group_first) return NULL;
            return record;
        }
    }
    return NULL;
}

void rune_layers_element_shaders(RuneGLLayers *layers, const uint32_t *records, size_t count,
                                 const void *context, RuneShaderImage image) {
    layers->shaders = records;
    layers->shader_context = context;
    layers->shader_image = image;
    layers->shader_stride = image ? 131 : 78;
    layers->shader_count = records && count <= SIZE_MAX / (layers->shader_stride * sizeof(uint32_t)) ? count : 0;
}

static const uint32_t *element_shader(const RuneGLLayers *layers, const void *instance) {
    if (!layers->shader_count || !instance || !layers->instances) return NULL;
    size_t index = ((const unsigned char *)instance - layers->instances) / 128;
    size_t lo = 0, hi = layers->shader_count;
    while (lo < hi) {
        size_t i = lo + (hi - lo) / 2;
        const uint32_t *record = layers->shaders + layers->shader_stride * i;
        if (record[0] < index) lo = i + 1;
        else if (record[0] > index) hi = i;
        else return record;
    }
    return NULL;
}

void rune_layers_filters(RuneGLLayers *layers, const uint32_t *records, size_t count) {
    layers->filters = records;
    layers->filter_count = records && count <= SIZE_MAX / (42 * sizeof(uint32_t)) ? count : 0;
    layers->instances = NULL;
}

static void unpack_filter(const RuneGLLayers *layers, const void *instance128, int tag, FrameStyle *style) {
    if (!layers->filter_count || !layers->instances) return;
    size_t index = ((const unsigned char *)instance128 - layers->instances) / 128;
    size_t lo = 0, hi = layers->filter_count;
    while (lo < hi) {
        size_t i = lo + (hi - lo) / 2;
        const uint32_t *record = layers->filters + 42 * i;
        if (record[0] < index) lo = i + 1;
        else if (record[0] > index) hi = i;
        else {
            if (record[1] == (uint32_t)tag) {
                while (i > 0 && record[-42] == index && record[-41] == (uint32_t)tag) {
                    --i;
                    record -= 42;
                }
                memcpy(style->filter, record + 2, sizeof(style->filter));
                style->filter_tag = tag;
                style->filter_index = i;
            }
            return;
        }
    }
}

static FrameStyle unpack_style(const RuneGLLayers *layers, int kind, const void *instance128) {
    FrameStyle style = {0};
    if (!instance128) return style;
    float lanes[28];
    uint32_t packed[4];
    memcpy(lanes, instance128, sizeof(lanes));
    memcpy(packed, (const unsigned char *)instance128 + sizeof(lanes), sizeof(packed));
    style.enabled = 1;
    memcpy(style.fade_stops, kind == 8 && lanes[19] == 9 ? lanes + 8 : layers->fade_stops_value,
           sizeof(style.fade_stops));
    if (kind == 8 && (lanes[19] == 4 || lanes[19] == 6 || lanes[19] == 7 || lanes[19] == 8))
        unpack_filter(layers, instance128, (int)lanes[19], &style);
    if (kind == 12 && lanes[18] == 1) unpack_filter(layers, instance128, 1, &style);
    if (kind == 8 && lanes[16] >= 0 && lanes[16] <= 65535 && truncf(lanes[16]) == lanes[16]) {
        unsigned flags = (unsigned)lanes[16];
        style.additive = (int)(flags & 1u);
        style.blend_mode = (int)((flags >> 1) & 127u);
        if (style.blend_mode > 11) style.blend_mode = 0;
    }
    // params.w: 1 = El.cache layer, 2 = El.shader layer.
    style.cached = kind == 8 && lanes[19] >= 0.5f && lanes[19] < 1.5f;
    if (style.cached) style.cache_key = rune_cache_key(lanes);
    memcpy(style.clip, lanes + 24, sizeof(style.clip));
    // Cached markers use radii for the cache key.
    if (kind == 8 && !style.cached) memcpy(style.hole, lanes + 4, sizeof(style.hole));
    style.pose[0] = lanes[14];
    style.pose[1] = lanes[15];
    style.pose[2] = lanes[13];
    style.pose[3] = lanes[11];
    if (kind == 8) unpack_matrix(&style, lanes, lanes[19]);
    for (int i = 0; i < 4; i++) {
        style.widths[i] = half_float(packed[i / 2] >> ((i % 2) * 16));
        uint32_t raw = (packed[2] >> (8 * i)) & 255u;
        float off = (float)(raw & 0x7fu) / 127.0f;
        style.offsets[i] = (raw & 0x80u) ? (off + 2.0f) : off;
    }
    if ((packed[3] & 0x60000000u) == 0x60000000u) {
        float step = packed[3] & 0x10000000u ? 2.0f : 0.5f;
        if (packed[3] & 0x80000000u) step = -step;
        for (int i = 0; i < 4; i++) style.corners[i] = step * (float)((packed[3] >> (7 * i)) & 127);
    } else {
        for (int i = 0; i < 4; i++) memcpy(style.corners + i, packed + 3, sizeof(float));
    }
    return style;
}

static Edges intersect(Edges a, Edges b) {
    return (Edges){fmaxf(a.x0,b.x0), fmaxf(a.y0,b.y0), fminf(a.x1,b.x1), fminf(a.y1,b.y1)};
}

static Edges expand(Edges b, float grow) {
    return (Edges){b.x0-grow, b.y0-grow, b.x1+grow, b.y1+grow};
}

static void include_edges(Edges *bounds, Edges other) {
    if (other.x1 <= other.x0 || other.y1 <= other.y0) return;
    if (bounds->x1 <= bounds->x0 || bounds->y1 <= bounds->y0) {
        *bounds = other;
        return;
    }
    *bounds = (Edges){fminf(bounds->x0,other.x0), fminf(bounds->y0,other.y0),
                      fmaxf(bounds->x1,other.x1), fmaxf(bounds->y1,other.y1)};
}

static Edges clip_edges(const float *clip) {
    return (Edges){clip[0], clip[1], clip[2], clip[3]};
}

static Edges rotated(Edges b, float angle, const float *pivot) {
    if (angle == 0 || b.x1 <= b.x0 || b.y1 <= b.y0) return b;
    float c = cosf(angle), s = sinf(angle);
    Edges result = {FLT_MAX, FLT_MAX, -FLT_MAX, -FLT_MAX};
    for (int i = 0; i < 4; ++i) {
        float dx = (i & 1 ? b.x1 : b.x0) - pivot[0], dy = (i & 2 ? b.y1 : b.y0) - pivot[1];
        float x = pivot[0] + c*dx - s*dy, y = pivot[1] + s*dx + c*dy;
        result.x0 = fminf(result.x0, x);
        result.y0 = fminf(result.y0, y);
        result.x1 = fmaxf(result.x1, x);
        result.y1 = fmaxf(result.y1, y);
    }
    return result;
}

// COMPOSITE has no influence outside the clip. Include the antialiased edge.
/* Clip each edge against w >= epsilon before perspective division.
 * The output bounds include newly created near-plane intersections. */
static Edges transformed(Edges b, const FrameStyle *style, int inverse) {
    if (!style->transformed) return rotated(b, inverse ? -style->pose[2] : style->pose[2], style->pose);
    Edges empty = {0};
    if (style->transformed < 0 || b.x1 <= b.x0 || b.y1 <= b.y0) return empty;
    const double *m = inverse ? style->inverse : style->matrix;
    const double eps = 1e-6;
    const double xs[] = {b.x0, b.x1, b.x1, b.x0}, ys[] = {b.y0, b.y0, b.y1, b.y1};
    Edges result = {FLT_MAX, FLT_MAX, -FLT_MAX, -FLT_MAX};
    for (int n = 0; n < 4; ++n) {
        const int previous = (n + 3) % 4;
        const double w = m[6]*xs[n] + m[7]*ys[n] + m[8];
        const double old = m[6]*xs[previous] + m[7]*ys[previous] + m[8];
        const int crosses = (w >= eps) != (old >= eps);
        for (int j = 0; j <= crosses; ++j) {
            if (!j && w < eps) continue;
            const double t = j ? fmin(1, fmax(0, (eps - old)/(w - old))) : 1;
            const double x = j ? xs[previous] + t*(xs[n] - xs[previous]) : xs[n];
            const double y = j ? ys[previous] + t*(ys[n] - ys[previous]) : ys[n];
            const double z = fmax(eps, m[6]*x + m[7]*y + m[8]);
            float px = (float)fmin(1e7, fmax(-1e7, (m[0]*x + m[1]*y + m[2])/z));
            float py = (float)fmin(1e7, fmax(-1e7, (m[3]*x + m[4]*y + m[5])/z));
            result.x0 = fminf(result.x0, px); result.x1 = fmaxf(result.x1, px);
            result.y0 = fminf(result.y0, py); result.y1 = fmaxf(result.y1, py);
        }
    }
    return result.x0 < result.x1 && result.y0 < result.y1 ? result : empty;
}

static Edges smear_bounds(Edges e, const FrameStyle *style) {
    if (style->filter_tag == 6) {
        float dx = fminf(64, fmaxf(0, style->filter[8]));
        float dy = fminf(64, fmaxf(0, style->filter[9]));
        e = (Edges){e.x0 - dx, e.y0 - dy, e.x1 + dx, e.y1 + dy};
    }
    if (style->filter_tag == 8) {
        const float *r = style->filter;
        e = (Edges){e.x0-ceilf(r[0]), e.y0-ceilf(r[1]), e.x1+ceilf(r[2]), e.y1+ceilf(r[3])};
    }
    return e;
}

/* Inverse reach, for the source pixels which can cast into a final clip. */
static Edges source_bounds(Edges e, const FrameStyle *style) {
    if (style->filter_tag != 8) return smear_bounds(e, style);
    const float *r = style->filter;
    return (Edges){e.x0-ceilf(r[2]), e.y0-ceilf(r[3]), e.x1+ceilf(r[0]), e.y1+ceilf(r[1])};
}

void rune_layers_damage_clip(RuneGLLayers *layers, int left, int top, int right, int bottom) {
    layers->plan_cursor = 0;
    layers->damage_clip[0] = left;
    layers->damage_clip[1] = top;
    layers->damage_clip[2] = right;
    layers->damage_clip[3] = bottom;
}

static void clip_composite(RuneGLLayers *layers, const float *p, const FrameStyle *style,
                           const float *source) {
    Target dst = layers->levels[layers->depth].target;
    const float *c = style->enabled ? style->clip : p + 24;
    float right = style->enabled ? c[2] : c[0] + c[2];
    float bottom = style->enabled ? c[3] : c[1] + c[3];
    Edges clip = {c[0], c[1], right, bottom};
    if (source) {
        // A retained tile may be much smaller than its enclosing viewport.
        // Only covered samples can change the destination under source-over or additive blending.
        Edges quad = {source[0], source[1], source[0] + source[2], source[1] + source[3]};
        clip = intersect(clip, expand(smear_bounds(transformed(quad, style, 0), style), 1));
    }
    int x0 = (int)fminf(dst.width, fmaxf(0, floorf(clip.x0 - dst.x - 0.5f)));
    int y0 = (int)fminf(dst.height, fmaxf(0, floorf(clip.y0 - dst.y - 0.5f)));
    int x1 = (int)fmaxf(x0, fminf(dst.width, ceilf(clip.x1 - dst.x + 0.5f)));
    int y1 = (int)fmaxf(y0, fminf(dst.height, ceilf(clip.y1 - dst.y + 0.5f)));
    if (!layers->depth && layers->damage_clip[2] > 0) {
        if (x0 < layers->damage_clip[0]) x0 = layers->damage_clip[0];
        if (y0 < layers->damage_clip[1]) y0 = layers->damage_clip[1];
        if (x1 > layers->damage_clip[2]) x1 = layers->damage_clip[2];
        if (y1 > layers->damage_clip[3]) y1 = layers->damage_clip[3];
        if (x1 < x0) x1 = x0;
        if (y1 < y0) y1 = y0;
    }
    layers->gl->Scissor(x0, dst.height - y1, x1 - x0, y1 - y0);
    layers->gl->Enable(GL_SCISSOR_TEST);
}

static float blur_support(const Level *level) {
    return level->primitive[19] < 0.05f ? 0 : ceilf(3 * fminf(64, level->primitive[19]));
}

static void begin_frame_bounds(RuneGLLayers *layers, Level *next) {
    const Level *parent = &layers->levels[layers->depth];
    const float *p = next->primitive;
    next->edges = (Edges){p[0], p[1], p[0]+p[2], p[1]+p[3]};
    next->support = parent->support + blur_support(next);
    if (next->style.filter_tag == 6) next->support += fmaxf(next->style.filter[8], next->style.filter[9]);
    if (next->style.filter_tag == 8)
        for (int i = 0; i < 4; ++i)
            next->support = fmaxf(next->support, parent->support + ceilf(next->style.filter[i]));
    next->limit = layers->depth && !parent->free_to_rotate ?
        source_bounds(expand(intersect(clip_edges(parent->style.clip), parent->limit), blur_support(parent)), &parent->style) :
        (Edges){-FLT_MAX,-FLT_MAX,FLT_MAX,FLT_MAX};
    next->window = layers->depth ? parent->window : (Edges){0, 0, layers->width, layers->height};
    if (layers->depth && parent->style.cached) {
        next->window = parent->edges;
        next->limit = parent->edges;
    }
    next->free_to_rotate = parent->free_to_rotate || next->style.pose[2] != 0 || next->style.transformed;
    if (next->free_to_rotate) {
        Edges outer = parent->free_to_rotate ? parent->frame :
            expand((Edges){0,0,layers->width,layers->height}, parent->support);
        Edges shown = intersect(outer, clip_edges(next->style.clip));
        next->frame = transformed(shown, &next->style, 1);
    }
}

static void include_instance(RuneGLLayers *layers, const void *instance128) {
    if (!layers->depth) return;
    Level *level = &layers->levels[layers->depth];
    if (level->style.cached) return;
    const float *p = (const float *)instance128;
    int kind = (int)roundf(p[17]);
    Edges bounds = {p[0], p[1], p[0]+p[2], p[1]+p[3]};
    float grow = 1;
    if (kind == 2) {
        float pivot[] = {p[0]+p[2]*0.5f,p[1]+p[3]*0.5f};
        bounds = rotated(bounds, p[16], pivot);
        grow = 0;
    } else if (kind == 1) {
        grow += p[18] * 3;
    } else if (kind == 12) {
        grow += p[18];
    } else if (kind == 0 || kind == 4 || kind == 10 || kind == 11) {
        grow += p[18] * 2;
    }
    include_edges(&level->edges, intersect(expand(bounds, grow), clip_edges(p+24)));
}

static void finish_frame_bounds(RuneGLLayers *layers, const Level *child, LayerPlan *plan) {
    plan->subtree_end = layers->plan_count;
    Edges clip = child->free_to_rotate ? child->frame : intersect(clip_edges(child->style.clip), child->limit);
    /* Neither blur support nor outward rounding can turn an empty
     * fractional clip into a visible isolated scope. */
    if (plan->hidden || !(clip.x1 > clip.x0 && clip.y1 > clip.y0)) {
        plan->hidden = 1;
        return;
    }
    Edges visible = expand(intersect(child->edges, source_bounds(clip, &child->style)), blur_support(child));
    if (!child->free_to_rotate) {
        visible = intersect(visible, expand(child->window, child->support));
    } else if (visible.x1 > visible.x0 && visible.y1 > visible.y0 &&
               !blur_support(child) && child->style.filter_tag != 6 && child->style.filter_tag != 8 &&
               child->edges.x0 >= -1 && child->edges.y0 >= -1 &&
               child->edges.x1 <= layers->width + 1.0f && child->edges.y1 <= layers->height + 1.0f) {
        /* Keep a full viewport-sized raster and 1 px AA fringe while
         * the affine composite overshoots. The final clip still applies. */
        visible = child->edges;
    }
    plan->hidden |= child->style.transformed < 0 || visible.x1 <= visible.x0 || visible.y1 <= visible.y0;
    if (plan->hidden) return;
    // The cached rectangle includes offscreen content that can later scroll
    // into view. An oversized cache renders only its visible portion.
    double w = ceil(child->edges.x1) - floor(child->edges.x0);
    double h = ceil(child->edges.y1) - floor(child->edges.y0);
    int bytes_per_pixel = layers->format == GL_RGBA16F ? 8 : 4;
    plan->retain = child->style.cached && w > 0 && h > 0 && w <= 4096 && h <= 4096 &&
        w*h*bytes_per_pixel <= (double)rune_cache_budget_bytes(layers->cache);
    Edges b = plan->retain ? child->edges : visible;
    if (scroll_strip(&child->style)) {
        const float *crop = child->style.filter + 24;
        b = intersect(b, (Edges){crop[0], crop[1], crop[2], crop[3]});
        if (b.x0 >= b.x1 || b.y0 >= b.y1) {
            plan->hidden = 1;
            return;
        }
    }
    b = (Edges){floorf(b.x0), floorf(b.y0), ceilf(b.x1), ceilf(b.y1)};
    Level *parent = &layers->levels[layers->depth];
    if (layers->depth && !parent->style.cached) include_edges(&parent->edges, smear_bounds(transformed(b, &child->style, 0), &child->style));
    plan->rect[0] = b.x0;
    plan->rect[1] = b.y0;
    plan->rect[2] = fmaxf(0, b.x1 - b.x0);
    plan->rect[3] = fmaxf(0, b.y1 - b.y0);
}

static void swap_target(Target *a, Target *b) {
    Target old = *a;
    *a = *b;
    *b = old;
}

// The isolated source and output must be distinct, even with nested
// shaders. Swap the pooled scratch and child so blur and compositing
// consume the shader result in their normal order.
static int shade_element(RuneGLLayers *layers, Level *child, const uint32_t *record,
                         char *error, size_t capacity) {
    Target src = child->target;
    if (!ensure_size(layers, &layers->spare, src.x, src.y, src.width, src.height,
                     src.format, error, capacity)) return 0;
    const RuneGLAPI *gl = layers->gl;
    uint32_t words[124] = {0};
    if (layers->shader_image) {
        memcpy(words, record + 7, sizeof(words));
        for (int i = 0; i < 4; ++i) {
            GLuint image = 0;
            uint32_t *slot = words + 76 + 12 * i;
            if (!layers->shader_image(layers->shader_context, record[3 + i], &image, &slot[10]))
                memset(slot, 0, 12 * sizeof(uint32_t));
            gl->ActiveTexture(GL_TEXTURE0 + 1 + i);
            gl->BindTexture(GL_TEXTURE_2D, image);
        }
    } else {
        memcpy(words, record + 2, 76 * sizeof(uint32_t));
    }
    float bounds[4];
    memcpy(bounds, words + 4, sizeof(bounds));
    bounds[0] += src.x;
    bounds[1] += src.y;
    const float *rect = layers->plans[child->plan_index].rect;
    bounds[2] = rect[2];
    bounds[3] = rect[3];
    memcpy(words + 4, bounds, sizeof(bounds));
    if (!layers->shader_buffer || memcmp(layers->shader_block, words, sizeof(words))) {
        if (!layers->shader_buffer) gl->GenBuffers(1, &layers->shader_buffer);
        if (!layers->shader_buffer) return fail(error, capacity, "Rune element shader uniforms unavailable");
        gl->BindBuffer(GL_UNIFORM_BUFFER, layers->shader_buffer);
        gl->BufferData(GL_UNIFORM_BUFFER, sizeof(words), words, GL_STREAM_DRAW);
        memcpy(layers->shader_block, words, sizeof(words));
    }
    gl->BindBufferRange(GL_UNIFORM_BUFFER, 0, layers->shader_buffer, 0, sizeof(words));
    gl->Disable(GL_SCISSOR_TEST);
    gl->Disable(GL_BLEND);
    clear_target(layers, layers->spare, 0, 0, 0, 0);
    // The isolated allocation is bucketed. Shade only its top-left
    // logical subrect, as the WGSL viewport and layer_size require.
    gl->Viewport(0, src.height - (int)rect[3], (int)rect[2], (int)rect[3]);
    gl->UseProgram(record[1]);
    gl->BindVertexArray(layers->vao);
    gl->ActiveTexture(GL_TEXTURE0);
    gl->BindTexture(GL_TEXTURE_2D, src.texture);
    rune_gl_note_render_pass(gl);
    rune_gl_note_draw(gl);
    gl->DrawArrays(GL_TRIANGLES, 0, 3);
    swap_target(&child->target, &layers->spare);
    rune_cache_record_pass(layers->cache);
    layers->scratch_used = 1;
    return 1;
}


static int can_composite(const RuneGLLayers *layers, const Target *t,
                         const uint64_t *stamp, const float *rect) {
    return t->texture && t->format == layers->format &&
        t->rendered[0] == stamp[0] && t->rendered[1] == stamp[1] &&
        t->x == rect[0] && t->y == rect[1] &&
        t->logical_width == rect[2] && t->logical_height == rect[3];
}

static int composite_temporary(RuneGLLayers *layers, const float *marker, const void *instance) {
    size_t i = layers->plan_cursor;
    const uint64_t *stamp = render_stamp(layers, i);
    if (!stamp || plan_marker(layers, &layers->plans[i]) != instance || layers->plans[i].pending_shader) return 0;
    // A shadow signature describes the alpha mask, never the sharp content.
    if (((const float *)instance)[19] == 8) return 0;
    int clip[4];
    if (rune_layers_inline_clip(layers, instance, clip)) return 0;
    const float *rect = layers->plans[i].rect;
    if (layers->plans[i].strip) {
        FrameStyle style = unpack_style(layers, 8, instance);
        const float *crop = style.filter + 20;
        const float logical[4] = {crop[0], crop[1], crop[2]-crop[0], crop[3]-crop[1]};
        const Target *target = &layers->strips[layers->plans[i].strip - 1].filtered;
        if (!can_composite(layers, target, stamp, logical)) return 0;
        bind_effect(layers, marker, &style, 1);
        layers->gl->Uniform4f(layers->bound->source_rect, target->x, target->y, target->width, target->height);
        clip_composite(layers, marker, &style, logical);
        pass(layers, COMPOSITE, layers->levels[layers->depth].target.fbo, target->texture, 0);
        layers->gl->Disable(GL_SCISSOR_TEST);
        return 1;
    }
    size_t depth = (size_t)layers->depth + 1;
    if (depth >= layers->capacity) return 0;
    Target *target = &layers->levels[depth].target;
    if (!can_composite(layers, target, stamp, rect)) {
        /* Additional sibling pixels can survive in the existing bounded
         * spare pool. They are never authoritative for a retained cache. */
        Target *prior = NULL;
        for (size_t j = layers->parked_count; j > 0; --j) {
            Target *p = &layers->parked[j-1];
            if (p->scope == i && can_composite(layers, p, stamp, rect)) {
                prior = p;
                break;
            }
        }
        if (!prior) return 0;
        prior->parked_frame = layers->frame;
        target = prior;
    } else if (layers->used_depth < depth) {
        layers->used_depth = depth;
    }
    FrameStyle style = unpack_style(layers, 8, instance);
    bind_effect(layers, marker, &style, 1);
    layers->gl->Uniform4f(layers->bound->source_rect, target->x, target->y, target->width, target->height);
    clip_composite(layers, marker, &style, rect);
    pass(layers, COMPOSITE, layers->levels[layers->depth].target.fbo, target->texture, 0);
    layers->gl->Disable(GL_SCISSOR_TEST);
    return 1;
}

int rune_layers_cache_composite(RuneGLLayers *layers, const float *marker, const void *instance128) {
    const float cache_flag = ((const float *)instance128)[19];
    if (cache_flag < 0.5f || cache_flag >= 1.5f)
        return composite_temporary(layers, marker, instance128);
    FrameStyle style = unpack_style(layers, 8, instance128);
    GLuint texture = rune_cache_lookup(layers->cache, style.cache_key);
    if (!texture) return 0;
    if (!(marker[2] > 0 && marker[3] > 0)) return 1;
    // The miss raster uses outward-rounded device pixels. Apply the same
    // placement to a hit, including when its logical origin is fractional.
    float x = floorf(marker[0]), y = floorf(marker[1]);
    float destination[4] = {x, y, ceilf(marker[0] + marker[2]) - x, ceilf(marker[1] + marker[3]) - y};
    Level *parent = &layers->levels[layers->depth];
    if (layers->depth && !parent->style.cached) {
        Edges rect = {marker[0], marker[1], marker[0]+marker[2], marker[1]+marker[3]};
        include_edges(&parent->edges, transformed(rect, &style, 0));
    }
    bind_effect(layers, marker, &style, 1);
    layers->gl->Uniform4fv(layers->bound->source_rect, 1, destination);
    clip_composite(layers, marker, &style, destination);
    pass(layers, COMPOSITE, parent->target.fbo, texture, 0);
    layers->gl->Disable(GL_SCISSOR_TEST);
    return 1;
}

/* A tile's final row or column can end inside its allocation. Draw into
 * the bucket, but composite only the exact, disjoint content rectangle.
 * Reusing the usual 1 px expanded layer scissor here would double-blend
 * semitransparent seams between adjacent tiles. */
static void composite_tile(RuneGLLayers *layers, const RuneGLTileJob *job, const float *marker,
                           const void *instance, Target tile) {
    const Target dst = layers->levels[layers->depth].target;
    int left = (int)fmin(dst.width, fmax(0, (double)tile.x - dst.x));
    int top = (int)fmin(dst.height, fmax(0, (double)tile.y - dst.y));
    int right = (int)fmax(0, fmin(dst.width, (double)tile.x - dst.x + job->texture.width));
    int bottom = (int)fmax(0, fmin(dst.height, (double)tile.y - dst.y + job->texture.height));
    if (right <= left || bottom <= top) {
        layers->gl->BindFramebuffer(GL_FRAMEBUFFER, dst.fbo);
        return;
    }
    FrameStyle style = unpack_style(layers, 8, instance);
    bind_effect(layers, marker, &style, 1);
    const RuneGLAPI *gl = layers->gl;
    gl->Uniform4f(layers->bound->source_rect, (float)tile.x, (float)tile.y, (float)tile.width, (float)tile.height);
    gl->Scissor(left, dst.height - bottom, right - left, bottom - top);
    gl->Enable(GL_SCISSOR_TEST);
    pass(layers, COMPOSITE, dst.fbo, tile.texture, 0);
    gl->Disable(GL_SCISSOR_TEST);
}

int rune_layers_begin_tile(RuneGLLayers *layers, const RuneGLTileJob *job, const float *marker,
                           const void *instance, char *error, size_t capacity) {
    RuneGLCachedTexture tile = job->texture;
    RuneGLCachedLayer id = rune_cache_key(instance);
    if (tile.id.key != id.key || tile.id.signature != id.signature ||
        job->x < -524288 || job->x > 524288 || job->y < -524288 || job->y > 524288 ||
        (size_t)layers->depth + 1 >= layers->capacity)
        return fail(error, capacity, "Invalid Rune retained tile");
    Target target = {.format = layers->format, .x = job->x, .y = job->y,
                     .width = (int)((tile.width + 63u) & ~63u),
                     .height = (int)((tile.height + 63u) & ~63u)};
    int hit = 0;
    target.texture = rune_cache_tile(layers->cache, tile, layers->format, &target.fbo, &hit);
    if (!target.texture) return fail(error, capacity, "Could not allocate Rune retained tile");
    if (hit) {
        composite_tile(layers, job, marker, instance, target);
        return 1;
    }
    if (!job->render) return fail(error, capacity, "Rune retained tile is unavailable");
    Level *child = &layers->levels[layers->depth + 1];
    park_target(layers, &child->target);
    child->target = target; /* Borrowed until rune_layers_end_tile. */
    child->style = unpack_style(layers, 8, instance);
    layers->gl->Disable(GL_SCISSOR_TEST);
    clear_target(layers, target, 0, 0, 0, 0);
    layers->depth++;
    rune_cache_record_pass(layers->cache);
    return 2;
}

void rune_layers_end_tile(RuneGLLayers *layers, const RuneGLTileJob *job, const float *marker,
                          const void *instance) {
    Level *child = &layers->levels[layers->depth--];
    Target target = child->target;
    child->target = (Target){0};
    composite_tile(layers, job, marker, instance, target);
}

static void retain_layer(RuneGLLayers *layers, Level *child, const float rect[4], GLuint source) {
    // A cache can subsequently be moved into view. Only publish it when the
    // entire rasterized local rectangle exists on the source texture.
    Target *t = &child->target;
    float x = rect[0] - t->x, y = rect[1] - t->y;
    if (x < 0 || y < 0 || rect[2] <= 0 || rect[3] <= 0 ||
        x + rect[2] > t->width || y + rect[3] > t->height) return;
    // The planner normally isolates into exactly this rectangle. Hand the
    // rendered texture to the cache without allocating or copying another.
    int whole = source == t->texture && x == 0 && y == 0 && rect[2] == t->width && rect[3] == t->height;
    int stored = rune_cache_store(layers->cache, child->style.cache_key, layers->format, source,
                                  (int)x, t->height - (int)y - (int)rect[3], (int)rect[2], (int)rect[3], whole);
    if (whole && stored) {
        layers->gl->DeleteFramebuffers(1, &t->fbo);
        *t = (Target){0};
    }
}

static int reserve_level(RuneGLLayers *layers, char *error, size_t capacity) {
    if ((size_t)layers->depth + 1 < layers->capacity) return 1;
    if (layers->capacity > SIZE_MAX / sizeof(Level) / 2) return fail(error, capacity, "Rune GL layer stack overflow");
    size_t size = layers->capacity * 2;
    Level *larger = realloc(layers->levels, size * sizeof(Level));
    if (!larger) return fail(error, capacity, "Could not grow Rune GL layer stack");
    memset(larger + layers->capacity, 0, (size - layers->capacity) * sizeof(Level));
    layers->levels = larger;
    layers->capacity = size;
    return 1;
}

// Placement is needed before the first child draws. The ordered plan also lets
// retained layer hits skip child ranges without changing the stack of targets.
int rune_layers_plan(RuneGLLayers *layers, const void *instances, size_t count, int width, int height,
                     char *error, size_t capacity) {
    if (width != layers->width || height != layers->height || layers->depth) {
        return fail(error, capacity, "Invalid Rune GL layer planning state");
    }
    layers->instances = (const unsigned char *)instances;
    if (layers->incoming_plan && layers->incoming_plan == layers->kept_plan &&
        layers->kept_instances == count && layers->kept_width == width &&
        layers->kept_height == height && layers->kept_count > 0 &&
        !layers->shader_count && !layers->filter_count) {
        layers->plan_count = layers->kept_count;
        layers->kept_production_blur = layers->kept_filter || layers->backdrop_records > 0;
        layers->plan_hits++;
        return 1;
    }
    // Per-depth sibling counts belong to the plan. Resetting them on a
    // cache hit would let a changed page overwrite another sibling's
    // reserved texture before it is composited.
    for (size_t i = 1; i < layers->capacity; ++i) layers->levels[i].uses_this_frame = 0;
    // A failed rebuild must not turn a partial table into a reusable plan.
    layers->kept_plan = 0;
    size_t strip_count = 0;
    int needs_filter = 0;
    for (size_t i = 0; i < count; i++) {
        const float *p = (const float *)((const unsigned char *)instances + i*128);
        if (p[17] == 13 && p[16] > 0) needs_filter = 1;
        if (p[17] == 8) {
            if (p[18] >= 0.05f) needs_filter = 1;
            if (!reserve_level(layers, error, capacity)) return 0;
            if (layers->plan_count == layers->plan_capacity) {
                if (layers->plan_capacity > SIZE_MAX / sizeof(LayerPlan) / 2) return fail(error, capacity, "Rune GL plan overflow");
                size_t size = layers->plan_capacity ? layers->plan_capacity * 2 : 8;
                LayerPlan *plans = realloc(layers->plans, size * sizeof(LayerPlan));
                if (!plans) return fail(error, capacity, "Could not allocate Rune GL layer plan");
                layers->plans = plans;
                layers->plan_capacity = size;
            }
            Level *next = &layers->levels[layers->depth + 1];
            memcpy(next->primitive, p, 4*sizeof(float));
            next->primitive[19] = p[18];
            next->style = unpack_style(layers, 8, p);
            next->plan_index = layers->plan_count++;
            next->uses_this_frame++;
            layers->plans[next->plan_index] = (LayerPlan){
                .begin = i, .hidden = p[11] <= 0 || (layers->depth && layers->plans[layers->levels[layers->depth].plan_index].hidden)
            };
            begin_frame_bounds(layers, next);
            layers->depth++;
        } else if (p[17] == 9) {
            if (!layers->depth) continue;
            Level *child = &layers->levels[layers->depth--];
            LayerPlan *plan = &layers->plans[child->plan_index];
            const uint32_t *shader = element_shader(layers, plan_marker(layers, plan));
            if (shader && !shader[1]) {
                plan->pending_shader = 1;
                if (layers->shader_image && shader[2] == 1) plan->hidden = 1;
            }
            finish_frame_bounds(layers, child, plan);
            if (!plan->hidden && scroll_strip(&child->style)) plan->strip = ++strip_count;
            if (plan->begin + 1 == i) plan->retain = 0;
            // Propagate the transient unshaded state to cached ancestors.
            if (plan->pending_shader) {
                plan->retain = 0;
                if (layers->depth) layers->plans[layers->levels[layers->depth].plan_index].pending_shader = 1;
            }
        } else if (layers->depth) {
            include_instance(layers, p);
        }
    }
    if (layers->depth) {
        /* Open scopes never composite. Their closed descendants also must
         * stay out of the retained cache and cannot pin old textures. */
        size_t first = layers->levels[1].plan_index;
        for (size_t i = first; i < layers->plan_count; ++i) {
            layers->plans[i].hidden = 1;
            layers->plans[i].subtree_end = layers->plan_count;
        }
        layers->depth = 0;
    }
    if (strip_count != layers->strip_count && !resize_strips(layers, strip_count))
        return fail(error, capacity, "Could not allocate Rune scroll strips");
    layers->kept_production_blur = needs_filter;
    if (layers->incoming_plan && !layers->shader_count && !layers->filter_count) {
        layers->kept_plan = layers->incoming_plan;
        layers->kept_count = layers->plan_count;
        layers->kept_instances = count;
        layers->kept_width = width;
        layers->kept_height = height;
        layers->kept_filter = needs_filter;
    }
    return 1;
}

static LayerPlan *seek_plan(RuneGLLayers *layers, const void *instance128) {
    while (layers->plan_cursor < layers->plan_count && plan_marker(layers, &layers->plans[layers->plan_cursor]) != instance128) {
        layers->plan_cursor++;
    }
    return layers->plan_cursor < layers->plan_count ? &layers->plans[layers->plan_cursor] : NULL;
}

int rune_layers_should_skip(RuneGLLayers *layers, const void *instance128) {
    LayerPlan *plan = seek_plan(layers, instance128);
    return plan && plan->hidden;
}

/* A plain scissor has no intermediate blend or filter. Sending its
 * draws straight to the parent keeps the exact same quantization whether a
 * cached parent is tiled, monolithic, or drawn with caching disabled. */
int rune_layers_inline_clip(RuneGLLayers *layers, const void *instance, int out[4]) {
    if (layers->depth && rune_layers_additive(layers)) return 0;
    LayerPlan *plan = seek_plan(layers, instance);
    if (!plan || plan->hidden || plan->subtree_end != layers->plan_cursor + 1) return 0;
    const float *p = instance;
    if (p[11] != 1 || p[16] != 0 || p[18] != 0 || p[19] != 0 || p[13] != 0 || p[7] != 0) return 0;
    uint32_t fade[4];
    memcpy(fade, p + 28, sizeof(fade));
    if (fade[0] || fade[1] || fade[2] || fade[3]) return 0;
    const Target t = layers->levels[layers->depth].target;
    int xy[4];
    for (int i = 0; i < 4; ++i) {
        const float edge = p[24 + i];
        if (!isfinite(edge) || fabsf(edge - roundf(edge)) >= 0.001f) return 0;
        int dim = i % 2 ? t.height : t.width;
        int origin = i % 2 ? t.y : t.x;
        xy[i] = (int)fmax(0, fmin(dim, round((double)edge) - origin));
    }
    out[0] = xy[0];
    out[1] = t.height - xy[3];
    out[2] = xy[2] - xy[0];
    out[3] = xy[3] - xy[1];
    return 1;
}

/* Resolve only from the approved, immutable pyramid. A full backdrop
 * pass swaps the root and spare textures. A scissored pass must keep every
 * pixel outside the damage rect, so copy just the changed box back. */
int rune_layers_cached_backdrop(RuneGLLayers *layers, const void *instances, const void *instance128,
                                 const float *primitive, int x0, int y0, int x1, int y1,
                                 char *error, size_t capacity) {
    layers->instances = instances;
    const RuneGLBackdrop *record = packed_backdrop(layers, instance128);
    if (!record || !layers->production_blur || !layers->packed_epoch ||
        layers->packed_epoch != rune_gl_blur_epoch(layers->production_blur))
        return fail(error, capacity, "Expired Rune backdrop cache entry");
    FrameStyle style = unpack_style(layers, 12, instance128);
    if (primitive[16] <= 0 || style.pose[3] <= 0) return 1;
    const RuneGLBackdrop *group = layers->backdrops + record->group_first;
    Target *root = &layers->levels[0].target;
    GLuint filtered;
    if (!rune_gl_blur_batch(layers->production_blur, layers->format, root->width, root->height, root->texture,
                            primitive, group, record->group_count, (size_t)(record - group), 0,
                            &layers->backdrop_stats, &filtered, error, capacity)) return 0;
    if (!ensure_size(layers, &layers->spare, root->x, root->y, root->width, root->height,
                     root->format, error, capacity)) return 0;
    bind_effect(layers, primitive, &style, 0);
    const RuneGLAPI *gl = layers->gl;
    gl->Enable(GL_SCISSOR_TEST);
    gl->Scissor(x0, root->height-y1, x1-x0, y1-y0);
    pass(layers, BACKDROP, layers->spare.fbo, root->texture, filtered);
    gl->BindFramebuffer(GL_READ_FRAMEBUFFER, layers->spare.fbo);
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, root->fbo);
    gl->BlitFramebuffer(x0, root->height-y1, x1, root->height-y0, x0, root->height-y1,
                        x1, root->height-y0, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    gl->BindFramebuffer(GL_FRAMEBUFFER, root->fbo);
    layers->scratch_used = 1;
    layers->backdrop_stats.cached++;
    return 1;
}

/* Keep the exact 64-pixel bucket even at the corner of a size class.
 * A larger bucket can survive gradual shrink down to half its useful
 * area. Count each thin axis as one bucket to avoid resize churn. */
static int scope_fits(Target t, int w, int h, int bucket_w, int bucket_h, GLenum format) {
    if (!t.texture || t.format != format || t.width < w || t.height < h) return 0;
    if (t.width == bucket_w && t.height == bucket_h) return 1;
    return (uint64_t)t.width * t.height <= 2ull * (w < 64 ? 64 : w) * (h < 64 ? 64 : h);
}

static int ensure_scope(RuneGLLayers *layers, Level *level, const float rect[4], char *error, size_t capacity) {
    int w = (int)rect[2], h = (int)rect[3];
    int bw = (int)fmin(layers->max_texture_size, ceil(w / 64.0) * 64);
    int bh = (int)fmin(layers->max_texture_size, ceil(h / 64.0) * 64);
    Target *target = &level->target;
    if (level->uses_this_frame > 1 && target->scope != level->plan_index && reserved(layers, target)) {
        uint64_t bytes = target_bytes(*target);
        uint64_t budget = spare_bytes(layers);
        if (bytes <= budget) park_target(layers, target);
    }
    if (!scope_fits(*target, w, h, bw, bh, layers->format)) {
        /* Sequential GL siblings share a depth slot. Only siblings can
         * immediately reclaim a displaced texture in this frame. */
        if (level->uses_this_frame > 1) park_target(layers, target);
        else release_target(layers, target);
        for (size_t i = layers->parked_count; i > 0; --i) {
            if (reserved(layers, &layers->parked[i-1])) continue;
            if (!scope_fits(layers->parked[i-1], w, h, bw, bh, layers->format)) continue;
            *target = take_parked(layers, i-1);
            break;
        }
    }
    if (target->texture) {
        target->x = (int)rect[0];
        target->y = (int)rect[1];
        return 1;
    }
    return ensure_size(layers, target, (int)rect[0], (int)rect[1], bw, bh,
                       layers->format, error, capacity);
}

#include "drop_shadow.inc"

int rune_layers_frame_marker(RuneGLLayers *layers, int kind, const float *primitive,
                             const void *instance128, char *error, size_t capacity) {
    if (kind == 13) return 1;  // Effect slots have no scalar draw operation.
    if (kind == 8) {
        if (!instance128 && layers->depth >= REF_MAX_LAYER_DEPTH) return fail(error, capacity, "RuneRef layer stack overflow");
        if (!reserve_level(layers, error, capacity)) return 0;
        Level *next = &layers->levels[layers->depth + 1];
        memcpy(next->primitive, primitive, sizeof(next->primitive));
        next->style = unpack_style(layers, kind, instance128);
        if (!instance128) unpack_matrix(&next->style, primitive, primitive[35]);
        if (instance128) {
            if (!seek_plan(layers, instance128)) return fail(error, capacity, "Missing Rune GL layer plan");
            next->plan_index = layers->plan_cursor++;
            const float *rect = layers->plans[next->plan_index].rect;
            // A zero-coverage scope still consumes its balanced markers.
            if (rect[2] <= 0 || rect[3] <= 0) {
                if (!ensure_size(layers, &next->target, 0, 0, 1, 1, layers->format, error, capacity)) return 0;
            } else {
                if (!isfinite(rect[0]) || !isfinite(rect[1]) || (double)rect[0] < INT_MIN || (double)rect[0] > INT_MAX ||
                    (double)rect[1] < INT_MIN || (double)rect[1] > INT_MAX || rect[2] > layers->max_texture_size ||
                    rect[3] > layers->max_texture_size) {
                    return fail(error, capacity, "Rune GL isolated layer exceeds the supported render extent");
                }
                size_t strip = layers->plans[next->plan_index].strip;
                if (strip) {
                    ScrollStrip *pair = &layers->strips[strip - 1];
                    park_target(layers, &next->target);
                    swap_target(&next->target, &pair->capture);
                    if (!ensure_size(layers, &next->target, (int)rect[0], (int)rect[1], (int)rect[2],
                                     (int)rect[3], layers->format, error, capacity)) return 0;
                } else if (!layers->plans[next->plan_index].retain) {
                    if (!ensure_scope(layers, next, rect, error, capacity)) return 0;
                } else if (!ensure_size(layers, &next->target, (int)rect[0], (int)rect[1],
                                        (int)rect[2], (int)rect[3], layers->format, error, capacity)) return 0;
            }
        } else {
            if (!ensure_target(layers, &next->target, error, capacity)) return 0;
        }
        next->target.rendered[0] = next->target.rendered[1] = 0;
        clear_target(layers, next->target, 0, 0, 0, 0);
        layers->depth++;
        if ((size_t)layers->depth > layers->used_depth) layers->used_depth = (size_t)layers->depth;
        return 1;
    }
    if (kind == 9) {
        if (!layers->depth) return fail(error, capacity, "Unexpected Rune GL layer end");
        Level *child = &layers->levels[layers->depth--];
        Target *parent = &layers->levels[layers->depth].target;
        const float *p = child->primitive;
        GLuint filtered;
        float planned_rect[4];
        if (child->style.enabled) {
            memcpy(planned_rect, layers->plans[child->plan_index].rect, sizeof(planned_rect));
            if (planned_rect[2] <= 0 || planned_rect[3] <= 0) {
                layers->gl->BindFramebuffer(GL_FRAMEBUFFER, parent->fbo);
                return 1;
            }
        }
        if (child->style.enabled && layers->shader_count) {
            const uint32_t *shader = element_shader(layers, plan_marker(layers, &layers->plans[child->plan_index]));
            if (shader && shader[1] && !shade_element(layers, child, shader, error, capacity)) return 0;
        }
        bind_effect(layers, p, &child->style, 1);
        const Target *composite_source = &child->target;
        GLuint shadow_accum = 0;
        if (child->style.filter_tag == 8) {
            if (!shadow_prepare(layers, child, planned_rect, &shadow_accum, error, capacity)) return 0;
            filtered = child->target.texture;
        } else if (child->style.enabled && p[19] >= 0.05f && layers->production_blur) {
            float local_rect[] = {planned_rect[0]-child->target.x, planned_rect[1]-child->target.y,
                                  planned_rect[2], planned_rect[3]};
            layers->scratch_used = 1;
            if (!rune_gl_blur_draw(layers->production_blur, layers->format, child->target.width, child->target.height,
                                   child->target.texture, child->target.fbo, local_rect, p[19], 0, child->style.additive,
                                   &filtered, error, capacity)) return 0;
            int passes = rune_gl_layer_blur_passes(layers->production_blur);
            for (int i = 0; i < passes; ++i) rune_cache_record_pass(layers->cache);
            bind_effect(layers, p, &child->style, 1);
        } else if (child->style.filter_tag == 7) {
            Target src = child->target;
            size_t strip = layers->plans[child->plan_index].strip;
            ScrollStrip *pair = strip ? &layers->strips[strip - 1] : NULL;
            Target *tmp = pair ? &pair->filtered : &layers->spare;
            int x = src.x, y = src.y, w = src.width, h = src.height;
            if (pair) {
                const float *crop = child->style.filter + 20;
                x = (int)crop[0]; y = (int)crop[1];
                w = (int)(crop[2]-crop[0]); h = (int)(crop[3]-crop[1]);
                if (w < 1 || h < 1 || w > layers->max_texture_size || h > layers->max_texture_size)
                    return fail(error, capacity, "Invalid Rune scroll strip extent");
            }
            if (!ensure_size(layers, tmp, x, y, w, h, src.format, error, capacity)) return 0;
            layers->gl->Viewport(0, 0, w, h);
            layers->gl->Uniform4f(layers->bound->target_rect, x, y, w, h);
            layers->gl->Uniform4f(layers->bound->source_rect, src.x, src.y, src.width, src.height);
            pass(layers, SCROLL_BLUR, tmp->fbo, src.texture, 0);
            filtered = tmp->texture;
            composite_source = tmp;
            rune_cache_record_pass(layers->cache);
            if (pair) {
                const uint64_t *stamp = render_stamp(layers, child->plan_index);
                if (stamp && !layers->plans[child->plan_index].pending_shader) {
                    tmp->scope = child->plan_index;
                    tmp->logical_width = w;
                    tmp->logical_height = h;
                    memcpy(tmp->rendered, stamp, sizeof(tmp->rendered));
                }
                swap_target(&child->target, &pair->capture);
            }
            bind_effect(layers, p, &child->style, 1);
        } else if (child->style.enabled) {
            filtered = child->target.texture;
        } else if (!blur_target(layers, child->target.texture, p, p[19], &filtered, error, capacity)) return 0;
        if (layers->pose_closing) {
            // Transfer the resolved top-level texture out of the reusable
            // level. Later siblings must never overwrite a frozen capture.
            PoseTarget *slot = layers->pose_closing;
            if (!child->style.enabled || composite_source != &child->target || shadow_accum ||
                !filtered || filtered != child->target.texture)
                return fail(error, capacity, "Nonresident Rune pose layer");
            slot->target = child->target;
            child->target = (Target){0};
            slot->style = child->style;
            memcpy(slot->primitive, p, sizeof(slot->primitive));
            memcpy(slot->rect, planned_rect, sizeof(slot->rect));
            rune_cache_record_pass(layers->cache);
            layers->gl->BindFramebuffer(GL_FRAMEBUFFER, parent->fbo);
            return 1;
        }
        layers->gl->Uniform4f(layers->bound->source_rect, composite_source->x, composite_source->y,
                              composite_source->width, composite_source->height);
        if (child->style.enabled) {
            rune_cache_record_pass(layers->cache);
            if (layers->plans[child->plan_index].retain) retain_layer(layers, child, planned_rect, filtered);
        }
        if (child->style.enabled || p[18] < 0.5f) {
            clip_composite(layers, p, &child->style, child->style.enabled ? planned_rect : NULL);
            pass(layers, COMPOSITE, parent->fbo, filtered, shadow_accum);
            if (child->style.filter_tag == 8) shadow_reset_samplers(layers);
            layers->gl->Disable(GL_SCISSOR_TEST);
            if (child->style.enabled && child->style.filter_tag != 8 && filtered == child->target.texture &&
                !layers->plans[child->plan_index].pending_shader) {
                const uint64_t *stamp = render_stamp(layers, child->plan_index);
                if (stamp) {
                    child->target.scope = child->plan_index;
                    child->target.logical_width = (int)planned_rect[2];
                    child->target.logical_height = (int)planned_rect[3];
                    memcpy(child->target.rendered, stamp, sizeof(child->target.rendered));
                }
            }
        } else {
            if (!ensure_target(layers, &layers->spare, error, capacity)) return 0;
            pass(layers, ADD, layers->spare.fbo, filtered, parent->texture);
            swap_target(parent, &layers->spare);
        }
        return 1;
    }
    if (kind == 12) {
        FrameStyle style = unpack_style(layers, kind, instance128);
        float opacity = style.enabled ? style.pose[3] : (primitive[11] == 0 && primitive[19] == 0 ? 1 : primitive[11]);
        if (primitive[16] <= 0 || opacity <= 0 || (!style.enabled && layers->backdrop_count >= 4)) return 1;
        if (style.enabled && !layers->production_blur) return 1;
        layers->backdrop_count++;
        Target *current = &layers->levels[layers->depth].target;
        GLuint filtered;
        if (layers->production_blur) {
            float local_rect[] = {primitive[0]-current->x, primitive[1]-current->y, primitive[2], primitive[3]};
            layers->scratch_used = 1;
            const RuneGLBackdrop *record = packed_backdrop(layers, instance128);
            if (record) {
                const RuneGLBackdrop *group = layers->backdrops + record->group_first;
                int generate = layers->active_group != record->group_first ||
                    layers->packed_epoch != rune_gl_blur_epoch(layers->production_blur);
                if (!rune_gl_blur_batch(layers->production_blur, layers->format, current->width, current->height,
                                        current->texture, local_rect, group, record->group_count, (size_t)(record - group),
                                        generate, &layers->backdrop_stats, &filtered, error, capacity)) return 0;
                layers->active_group = record->group_first;
                layers->packed_epoch = layers->backdrop_stats.epoch;
            } else if (!rune_gl_blur_draw(layers->production_blur, layers->format, current->width, current->height,
                                   current->texture, 0, local_rect, primitive[16], 1, rune_layers_additive(layers),
                                   &filtered, error, capacity)) return 0;
        } else {
            // The standalone C reference initializer predates the optional pyramid shader.
            bind_effect(layers, primitive, &style, 0);
            if (!blur_target(layers, current->texture, primitive, primitive[16], &filtered, error, capacity)) return 0;
        }
        bind_effect(layers, primitive, &style, 0);
        if (!style.enabled) layers->gl->Uniform4f(layers->general.pose, 0, 0, 0, opacity);
        if (filtered == current->texture && !style.filter_tag) {
            layers->gl->BindFramebuffer(GL_FRAMEBUFFER, current->fbo);
            return 1;
        }
        if (!ensure_size(layers, &layers->spare, current->x, current->y, current->width, current->height,
                         current->format, error, capacity)) return 0;
        pass(layers, BACKDROP, layers->spare.fbo, current->texture, filtered);
        swap_target(current, &layers->spare);
        return 1;
    }
    return fail(error, capacity, "Unknown Rune GL layer marker");
}

int rune_layers_pose_close(RuneGLLayers *layers, size_t index, char *error, size_t capacity) {
    if (layers->depth != 1 || index >= layers->pose_count || layers->pose[index].ready)
        return fail(error, capacity, "Invalid Rune pose layer");
    layers->pose_closing = &layers->pose[index];
    int ok = rune_layers_frame_marker(layers, 9, NULL, NULL, error, capacity);
    layers->pose_closing = NULL;
    if (ok) {
        layers->pose[index].ready = 1;
        ++layers->pose_ready;
    }
    return ok;
}

int rune_layers_pose_composite(RuneGLLayers *layers, size_t index) {
    if (layers->depth || index >= layers->pose_count) return 0;
    const PoseTarget *slot = &layers->pose[index];
    if (!slot->ready) return 0;
    const Target *target = &slot->target;
    if (!target->texture) return slot->rect[2] <= 0 || slot->rect[3] <= 0;
    if (target->format != layers->format) return 0;
    bind_effect(layers, slot->primitive, &slot->style, 1);
    layers->gl->Uniform4f(layers->bound->source_rect, target->x, target->y, target->width, target->height);
    clip_composite(layers, slot->primitive, &slot->style, slot->rect);
    pass(layers, COMPOSITE, layers->levels[0].target.fbo, target->texture, 0);
    layers->gl->Disable(GL_SCISSOR_TEST);
    return 1;
}

int rune_layers_marker(RuneGLLayers *layers, int kind, const float *primitive, char *error, size_t capacity) {
    return rune_layers_frame_marker(layers, kind, primitive, NULL, error, capacity);
}

static void prepare_effect_copy(RuneGLLayers *layers, Target src, Target dst, const int rect[4]) {
    const RuneGLAPI *gl = layers->gl;
    gl->UseProgram(layers->program);
    gl->BindVertexArray(layers->vao);
    gl->Viewport(0, 0, dst.width, dst.height);
    gl->Uniform4f(layers->general.target_rect, dst.x, dst.y, dst.width, dst.height);
    gl->Uniform4f(layers->general.source_rect, src.x, src.y, src.width, src.height);
    gl->Disable(GL_DEPTH_TEST);
    gl->Disable(GL_STENCIL_TEST);
    gl->Disable(GL_CULL_FACE);
    gl->Disable(GL_RASTERIZER_DISCARD);
    gl->BindSampler(0, 0);
    gl->BindSampler(1, 0);
    if (!layers->es) {
        if (layers->production_frame && !layers->gamma) gl->Enable(GL_FRAMEBUFFER_SRGB);
        else gl->Disable(GL_FRAMEBUFFER_SRGB);
    }
    gl->ColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
    gl->Scissor(rect[0] - dst.x, dst.height - (rect[1] - dst.y) - rect[3], rect[2], rect[3]);
    gl->Enable(GL_SCISSOR_TEST);
}

GLenum rune_layers_effect_target(const RuneGLLayers *layers, int *in_layer) {
    if (in_layer) *in_layer = layers && layers->depth > 0;
    return layers ? layers->levels[layers->depth].target.format : 0;
}

int rune_layers_effect_begin(RuneGLLayers *layers, const void *instance128, GLuint *effect_fbo,
                            GLuint *backdrop_tex, int clip[4], char *error, size_t capacity) {
    const float *p = (const float *)instance128;
    const Target current = layers->levels[layers->depth].target;
    float bleed = fmaxf(0, p[18]);
    float x0 = floorf(fmaxf(p[0] - bleed, p[24])), y0 = floorf(fmaxf(p[1] - bleed, p[25]));
    float x1 = ceilf(fminf(p[0] + p[2] + bleed, p[26])), y1 = ceilf(fminf(p[1] + p[3] + bleed, p[27]));
    int local_x = (int)fminf(current.width, fmaxf(0, x0 - current.x));
    int local_y = (int)fminf(current.height, fmaxf(0, y0 - current.y));
    clip[0] = current.x + local_x;
    clip[1] = current.y + local_y;
    clip[2] = (int)fminf(current.width, fmaxf(local_x, x1 - current.x)) - local_x;
    clip[3] = (int)fminf(current.height, fmaxf(local_y, y1 - current.y)) - local_y;
    *effect_fbo = 0;
    *backdrop_tex = 0;
    if (!clip[2] || !clip[3]) return 1;
    layers->scratch_used = 1;
    if (!ensure_size(layers, &layers->spare, current.x, current.y, current.width, current.height,
                     current.format, error, capacity)) return 0;
    Target backdrop = current;
    if (p[16] >= 0.5f && (current.x || current.y || current.width != layers->width || current.height != layers->height)) {
        // Effect hooks sample their backdrop in global drawable coordinates.
        if (!ensure_target(layers, &layers->snapshot, error, capacity)) return 0;
        int full[] = {0, 0, layers->width, layers->height};
        prepare_effect_copy(layers, current, layers->snapshot, full);
        pass(layers, COPY, layers->snapshot.fbo, current.texture, 0);
        backdrop = layers->snapshot;
        layers->snapshot_used = 1;
    }
    prepare_effect_copy(layers, current, layers->spare, clip);
    pass(layers, COPY, layers->spare.fbo, current.texture, 0);
    *effect_fbo = layers->spare.fbo;
    *backdrop_tex = p[16] >= 0.5f ? backdrop.texture : 0;
    return 1;
}

void rune_layers_effect_end(RuneGLLayers *layers, const int clip[4], int commit) {
    Target destination = layers->levels[layers->depth].target;
    // Callback code can replace its viewport, scissor, and framebuffer. Only
    // publish the clipped pixels, and keep a failed draw out of the scene.
    prepare_effect_copy(layers, layers->spare, destination, clip);
    if (commit) pass(layers, COPY, destination.fbo, layers->spare.texture, 0);
    else layers->gl->BindFramebuffer(GL_FRAMEBUFFER, destination.fbo);
    layers->gl->Disable(GL_SCISSOR_TEST);
}

int rune_layers_present(RuneGLLayers *layers, unsigned framebuffer, char *error, size_t capacity) {
    if (layers->depth) return fail(error, capacity, "Unclosed Rune GL layer at presentation");
    const RuneGLAPI *gl = layers->gl;
    gl->UseProgram(layers->root_program);
    gl->BindVertexArray(layers->vao);
    gl->BindFramebuffer(GL_FRAMEBUFFER, framebuffer);
    gl->Viewport(0, 0, layers->width, layers->height);
    GLint encoding = GL_LINEAR;
    if (layers->es || layers->capture) {
        gl->GetFramebufferAttachmentParameteriv(GL_FRAMEBUFFER, framebuffer ? GL_COLOR_ATTACHMENT0 : GL_BACK,
                                               GL_FRAMEBUFFER_ATTACHMENT_COLOR_ENCODING, &encoding);
        if (!layers->es) {
            if (encoding == GL_SRGB) gl->Enable(GL_FRAMEBUFFER_SRGB);
            else gl->Disable(GL_FRAMEBUFFER_SRGB);
        }
    } else {
        // The native desktop presentation shader writes display-encoded RGB directly.
        gl->Disable(GL_FRAMEBUFFER_SRGB);
    }
    gl->Uniform1i(layers->srgb_blend, layers->gamma);
    gl->Uniform1i(layers->display_srgb, layers->capture ? layers->capture : encoding == GL_SRGB);
    pass(layers, layers->production_frame ? PRESENT_FRAME : PRESENT, framebuffer, layers->levels[0].target.texture, 0);
    for (size_t i = layers->used_depth + 1; i <= layers->previous_depth; ++i) {
        park_target(layers, &layers->levels[i].target);
    }
    layers->previous_depth = layers->used_depth;
    // A sharp replacement releases the layer filter scratch immediately.
    // Pyramids and effect snapshots each have a 60-submission grace period.
    layers->pyramid_used = layers->backdrop_count || layers->backdrop_records;
    if (layers->pyramid_used) {
        layers->blur_idle_frames = 0;
    } else if (++layers->blur_idle_frames == 60) {
        rune_gl_blur_drop_pyramid(layers->production_blur);
        layers->blur_idle_frames = 0;
    }
    if (layers->snapshot_used) {
        layers->snapshot_idle_frames = 0;
    } else if (layers->snapshot.texture && ++layers->snapshot_idle_frames == 60) {
        release_target(layers, &layers->snapshot);
        layers->snapshot_idle_frames = 0;
    }
    if (layers->held_layer_blur && !layers->kept_production_blur && !layers->pyramid_used)
        rune_gl_blur_drop_scratch(layers->production_blur);
    layers->held_layer_blur = layers->kept_production_blur;
    if (!layers->used_depth) trim_parked(layers, RESTING_BYTES);
    // A thousand layers can be transient. Keep an ordinary frame's planning
    // storage warm when the burst ends, including a layerless damage frame.
    size_t keep = layers->plan_count > 64 ? layers->plan_count : 64;
    if (layers->plan_capacity / 2 > keep) {
        LayerPlan *warm = realloc(layers->plans, keep * sizeof(*warm));
        if (warm) {
            layers->plans = warm;
            layers->plan_capacity = keep;
        }
    }
    return 1;
}
