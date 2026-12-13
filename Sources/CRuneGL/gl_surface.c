#include "gl_surface.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define RUNE_GL_RG 0x8227
#define RUNE_GL_RG8 0x822B

// GPU imports use a revisable pair. Byte frames rotate a bounded set of
// leased pairs per surface, keyed by both surface and publication.
typedef struct SurfaceImage {
    uint64_t key, version;
    int width, height, format, external, pooled;
    uint64_t chroma_bytes; // Retained UV storage can outlive a switch to RGBA.
    GLuint textures[2];
    struct SurfaceImage *next;
} SurfaceImage;

struct RuneGLSurfaces {
    const RuneGLAPI *gl;
    GLuint program, vao;
    GLint uniforms, hdr;
    GLint max_texture_size;
    float cached_uniforms[13][4], cached_hdr[4];
    uint64_t uniform_writes;
    SurfaceImage *images;
#if defined(__linux__)
    RuneGLAHBBlit *ahb;
#endif
};

static int fail(char *error, size_t capacity, const char *message) {
    if (error && capacity) snprintf(error, capacity, "%s", message);
    return 0;
}

static SurfaceImage *image_for(RuneGLSurfaces *s, uint64_t key) {
    for (SurfaceImage *entry = s->images; entry; entry = entry->next) {
        if (!entry->pooled && entry->key == key) return entry;
    }
    return NULL;
}

static SurfaceImage *version_for(RuneGLSurfaces *s, uint64_t key, uint64_t version) {
    for (SurfaceImage *entry = s->images; entry; entry = entry->next) {
        if (entry->key == key && entry->version == version) return entry;
    }
    return NULL;
}

static int configure(RuneGLSurfaces *s, int es, const char *vs, const char *fs,
                     char *error, size_t capacity) {
    const RuneGLAPI *gl = s->gl;
    GLuint program = rune_gl_program(gl, es, vs, fs, error, capacity);
    if (!program) return 0;
    GLuint vao = 0;
    gl->GenVertexArrays(1, &vao);
    GLint uniforms = gl->GetUniformLocation(program, "uSurface[0]");
    GLint plane0 = gl->GetUniformLocation(program, "uPlane0");
    GLint plane1 = gl->GetUniformLocation(program, "uPlane1");
    if (!vao || uniforms < 0 || plane0 < 0 || plane1 < 0) {
        gl->DeleteVertexArrays(1, &vao);
        gl->DeleteProgram(program);
        return fail(error, capacity, "native surface shader interface unavailable");
    }
    if (s->program) {
        gl->DeleteVertexArrays(1, &s->vao);
        gl->DeleteProgram(s->program);
    }
    s->program = program;
    s->vao = vao;
    s->uniforms = uniforms;
    s->hdr = gl->GetUniformLocation(program, "uHDR");
    s->uniform_writes = 0;
    gl->UseProgram(program);
    gl->Uniform1i(plane0, 0);
    gl->Uniform1i(plane1, 1);
    return 1;
}

RuneGLSurfaces *rune_surfaces_create(const RuneGLAPI *gl, int es, const char *vs,
                                     const char *fs, char *error, size_t capacity) {
    RuneGLSurfaces *s = calloc(1, sizeof(*s));
    if (!s) { fail(error, capacity, "unable to allocate surface renderer"); return NULL; }
    s->gl = gl;
    gl->GetIntegerv(GL_MAX_TEXTURE_SIZE, &s->max_texture_size);
    if (!configure(s, es, vs, fs, error, capacity)) { free(s); return NULL; }
    return s;
}

// Match SurfacePixelFormat. P010 keeps each little-endian component in an RG8
// pair so GLES 3 and desktop GL can filter it without a normalized-16 extension.
static int is_p010(int format) { return format == 5 || format == 6; }
static int is_biplanar(int format) { return format == 1 || format == 2 || is_p010(format); }
static int bytes_per_pixel(int format) {
    if (is_biplanar(format)) return is_p010(format) ? 2 : 1;
    return format == 4 ? 8 : 4;
}

static void upload(const RuneGLAPI *gl, GLuint texture, GLenum channels, GLint storage, GLenum type,
                   int w, int h, const uint8_t *bytes, int reuse) {
    gl->BindTexture(GL_TEXTURE_2D, texture);
    if (reuse) {
        gl->TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, w, h, channels, type, bytes);
    } else {
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        gl->TexImage2D(GL_TEXTURE_2D, 0, storage, w, h, 0, channels, type, bytes);
    }
}

static void upload_regions(const RuneGLAPI *gl, GLuint texture, GLenum channels, GLenum type,
                           const uint8_t *plane, int width, int bpp,
                           const RuneGLSurfaceUpdate *update, int chroma) {
    if (!update->count) return;
    gl->BindTexture(GL_TEXTURE_2D, texture);
    gl->PixelStorei(GL_UNPACK_ROW_LENGTH, width >> chroma);
    for (size_t i = 0; i < update->count; ++i) {
        const uint32_t *rect = update->rects + 4 * i;
        size_t offset = ((size_t)(rect[1] >> chroma) * width + rect[0]) * bpp;
        gl->TexSubImage2D(GL_TEXTURE_2D, 0, rect[0] >> chroma, rect[1] >> chroma,
                          rect[2] >> chroma, rect[3] >> chroma, channels, type, plane + offset);
    }
    gl->PixelStorei(GL_UNPACK_ROW_LENGTH, 0);
}

static int upload_image(RuneGLSurfaces *s, uint64_t key, uint64_t version, int width,
                         int height, int format, const uint8_t *plane0, size_t bytes0,
                         const uint8_t *plane1, size_t bytes1, RuneGLSurfaceCopy copy, RuneGLPlaneCopy copy_planes, void *source,
                         const RuneGLSurfaceUpdate *update, int pooled, char *error, size_t capacity) {
    if (!s || (!plane0 && !copy && !copy_planes) || width <= 0 || height <= 0 || width > 16384 || height > 16384 ||
        width > s->max_texture_size || height > s->max_texture_size || format < 0 || format > 6)
        return fail(error, capacity, "invalid native surface format or dimensions for this device");
    const int planar = is_biplanar(format), p010 = is_p010(format);
    const size_t first = (size_t)width * (size_t)height * bytes_per_pixel(format);
    if (planar && ((width | height) & 1)) return fail(error, capacity, "bi-planar surfaces require even dimensions");
    if ((copy && format != 3 && format != 4) || (copy_planes && !planar))
        return fail(error, capacity, "native copy callback does not match surface format");
    if (!copy && !copy_planes && (bytes0 != first ||
        bytes1 != (planar ? first / 2 : 0) || (planar && !plane1)))
        return fail(error, capacity, "invalid native surface plane byte counts");
    if (update && update->partial) {
        if (update->count > 64 || (update->count && !update->rects))
            return fail(error, capacity, "invalid native surface damage array");
        for (size_t i = 0; i < update->count; ++i) {
            const uint32_t *r = update->rects + 4 * i;
            if (r[0] >= (unsigned)width || r[1] >= (unsigned)height ||
                !r[2] || !r[3] || r[2] > (unsigned)width - r[0] || r[3] > (unsigned)height - r[1] ||
                (planar && ((r[0] | r[1] | r[2] | r[3]) & 1)))
                return fail(error, capacity, "invalid native surface damage bounds");
        }
    }
    SurfaceImage *entry = NULL;
    if (!update) entry = image_for(s, key);
    else if (update->previous) {
        entry = version_for(s, pooled ? key : update->previous, update->previous);
        if (entry && (!entry->pooled || entry->external))
            return fail(error, capacity, "byte upload cannot modify an external texture");
    }
    if (entry && entry->width == width && entry->height == height && entry->format == format && entry->version == version) return 1;
    const RuneGLAPI *gl = s->gl;
    if (!entry) {
        entry = calloc(1, sizeof(*entry));
        if (!entry) return fail(error, capacity, "unable to allocate native surface textures");
        gl->GenTextures(2, entry->textures);
        entry->key = key;
        entry->pooled = update != NULL;
        entry->next = s->images;
        s->images = entry;
    }
    /* An EGL image can point directly into the producer. Never use
     * TexSubImage to overwrite it when returning to ordinary uploads. */
    if (entry->external) {
        gl->DeleteTextures(2, entry->textures);
        gl->GenTextures(2, entry->textures);
        entry->width = 0;
        entry->chroma_bytes = 0;
        entry->external = 0;
    }
    int reuse = entry->width == width && entry->height == height && entry->format == format;
    gl->BindBuffer(GL_PIXEL_UNPACK_BUFFER, 0);
    gl->PixelStorei(GL_UNPACK_ALIGNMENT, 1);
    gl->PixelStorei(GL_UNPACK_ROW_LENGTH, 0);
    gl->PixelStorei(GL_UNPACK_SKIP_PIXELS, 0);
    gl->PixelStorei(GL_UNPACK_SKIP_ROWS, 0);
    gl->ActiveTexture(GL_TEXTURE0);
    const int partial = reuse && update && update->partial;
    if (partial) {
        upload_regions(gl, entry->textures[0], planar ? (p010 ? RUNE_GL_RG : GL_RED) : GL_RGBA,
                       format == 4 ? GL_HALF_FLOAT : GL_UNSIGNED_BYTE, plane0, width, bytes_per_pixel(format), update, 0);
        if (planar) upload_regions(gl, entry->textures[1], p010 ? GL_RGBA : RUNE_GL_RG,
                                  GL_UNSIGNED_BYTE, plane1, width, bytes_per_pixel(format), update, 1);
    } else if ((!copy && !copy_planes) || !reuse) {
        GLenum channels = planar ? (p010 ? RUNE_GL_RG : GL_RED) : GL_RGBA;
        GLint storage = planar ? (p010 ? RUNE_GL_RG8 : GL_R8) : (format == 4 ? GL_RGBA16F : GL_RGBA8);
        upload(gl, entry->textures[0], channels, storage, format == 4 ? GL_HALF_FLOAT : GL_UNSIGNED_BYTE,
               width, height, plane0, reuse);
    }
    if (!partial && planar && (!copy_planes || !reuse))
        upload(gl, entry->textures[1], p010 ? GL_RGBA : RUNE_GL_RG, p010 ? GL_RGBA8 : RUNE_GL_RG8, GL_UNSIGNED_BYTE,
               width / 2, height / 2, plane1, reuse);
    int copied = copy_planes ? copy_planes(source, entry->textures[0], entry->textures[1])
                             : !copy || copy(source, entry->textures[0]);
    if (gl->GetError() != GL_NO_ERROR || !copied) {
        /* A failed ring writer drops this slot. Reclaim it immediately,
         * even if the caller keeps retrying without completing a draw. */
        if (entry->pooled) {
            rune_surfaces_trim_slot(s, entry->key, entry->version);
        } else {
            entry->width = 0; // force reallocating both planes on retry
        }
        return fail(error, capacity, "native surface texture upload failed");
    }
    if (planar) entry->chroma_bytes = first / 2;
    entry->width = width;
    entry->height = height;
    entry->format = format;
    entry->key = key;
    entry->version = version;
    return 1;
}

int rune_surfaces_upload(RuneGLSurfaces *s, uint64_t key, uint64_t version, int width,
                         int height, int format, const uint8_t *plane0, size_t bytes0,
                         const uint8_t *plane1, size_t bytes1, RuneGLSurfaceCopy copy, RuneGLPlaneCopy copy_planes, void *source,
                         char *error, size_t capacity) {
    return upload_image(s, key, version, width, height, format, plane0, bytes0, plane1, bytes1,
                        copy, copy_planes, source, NULL, 0, error, capacity);
}

int rune_surfaces_upload_regions(RuneGLSurfaces *s, uint64_t key, uint64_t version, int width, int height,
                            int format, const uint8_t *plane0, size_t bytes0, const uint8_t *plane1,
                            size_t bytes1, RuneGLSurfaceUpdate update, char *error, size_t capacity) {
    return upload_image(s, key, version, width, height, format, plane0, bytes0, plane1, bytes1,
                        NULL, NULL, NULL, &update, 1, error, capacity);
}

#if defined(__linux__)
int rune_surfaces_import_external(RuneGLSurfaces *s, uint64_t key, uint64_t version, int width,
                                  int height, int format, const RuneGLExternalImage *source) {
    if (!s || !source || width < 1 || height < 1 || width > 16384 || height > 16384 ||
        width > s->max_texture_size || height > s->max_texture_size || format < 0 || format > 6 ||
        (is_biplanar(format) && ((width | height) & 1))) return 0;
    const RuneGLAPI *gl = s->gl;
    GLuint textures[2] = {0};
    gl->GenTextures(2, textures);
    if (!textures[0] || !textures[1] ||
        !rune_gl_external_textures(gl, width, height, format, source, textures, &s->ahb)) {
        gl->DeleteTextures(2, textures);
        return 0;
    }
    SurfaceImage *entry = image_for(s, key);
    if (entry) {
        gl->DeleteTextures(2, entry->textures);
    } else {
        entry = calloc(1, sizeof(*entry));
        if (!entry) {
            gl->DeleteTextures(2, textures);
            return 0;
        }
        entry->next = s->images;
        s->images = entry;
        entry->key = key;
    }
    entry->textures[0] = textures[0];
    entry->textures[1] = textures[1];
    entry->width = width;
    entry->height = height;
    entry->format = format == 0 ? 3 : format; /* EGL exposes canonical RGBA. */
    entry->version = version;
    entry->chroma_bytes = is_biplanar(format) ? (uint64_t)width * height * bytes_per_pixel(format) / 2 : 0;
    entry->external = 1;
    return 1;
}
#endif

void rune_surfaces_resources(const RuneGLSurfaces *s, RuneGLResources *out) {
    for (const SurfaceImage *image = s->images; image; image = image->next) {
        rune_gl_add_resource(&out->surfaces, (uint64_t)image->width * image->height * bytes_per_pixel(image->format));
        rune_gl_add_resource(&out->surfaces, image->chroma_bytes);
    }
}

static int draw_surface(RuneGLSurfaces *s, float width, float height, float origin_x, float origin_y, int blend,
                        const RuneGLSurfaceDraw *draw, char *error, size_t capacity) {
    if (!s || !s->program || !draw) return fail(error, capacity, "native surface renderer unconfigured");
    const int punch = draw->uniforms[7][0] < 0;
    if (punch) blend = -1;
    SurfaceImage *entry = punch ? NULL : version_for(s, draw->key, draw->version);
    if (!punch && (!entry || entry->width == 0 || entry->version != draw->version))
        return fail(error, capacity, "native surface draw references an unavailable texture revision");
    const RuneGLAPI *gl = s->gl;
    gl->UseProgram(s->program);
    // The shader and uniform storage belong to this renderer. Skip unchanged
    // state and compare the *effective* viewport, including isolated targets.
    float values[13][4];
    memcpy(values, draw->uniforms, sizeof(values));
    values[0][0] = width;
    values[0][1] = height;
    values[0][2] = origin_x;
    values[0][3] = origin_y;
    // GPU-copied BGRA textures expose canonical RGBA samples.
    if (entry && entry->format == 3 && values[7][0] == 0) values[7][0] = 3;
    int full = !s->uniform_writes || memcmp(s->cached_uniforms + 1, values + 1, 12 * sizeof(values[0]));
    int viewport = full || memcmp(s->cached_uniforms, values, sizeof(values[0]));
    int hdr = s->hdr >= 0 && (!s->uniform_writes || memcmp(s->cached_hdr, draw->hdr, sizeof(draw->hdr)));
    if (viewport) {
        gl->Uniform4fv(s->uniforms, full ? 13 : 1, values[0]);
        memcpy(s->cached_uniforms, values, sizeof(values));
    }
    if (hdr) {
        gl->Uniform4fv(s->hdr, 1, draw->hdr);
        memcpy(s->cached_hdr, draw->hdr, sizeof(draw->hdr));
    }
    if (viewport || hdr) s->uniform_writes++;
    gl->BindVertexArray(s->vao);
    gl->Enable(GL_BLEND);
    gl->BlendEquation(GL_FUNC_ADD);
    gl->BlendFunc(blend < 0 ? GL_ZERO : GL_ONE, blend > 0 ? GL_ONE : GL_ONE_MINUS_SRC_ALPHA);
    gl->ActiveTexture(GL_TEXTURE0);
    gl->BindTexture(GL_TEXTURE_2D, entry ? entry->textures[0] : 0);
    gl->ActiveTexture(GL_TEXTURE1);
    gl->BindTexture(GL_TEXTURE_2D, entry ? entry->textures[is_biplanar(entry->format) ? 1 : 0] : 0);
    rune_gl_note_draw(gl);
    gl->DrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    return 1;
}

int rune_surfaces_draw(RuneGLSurfaces *s, int width, int height, int origin_x, int origin_y, int additive,
                       const RuneGLSurfaceDraw *draw, char *error, size_t capacity) {
    return draw_surface(s, width, height, origin_x, origin_y, additive, draw, error, capacity);
}

void rune_surfaces_trim_slot(RuneGLSurfaces *s, uint64_t key, uint64_t version) {
    if (!s) return;
    for (SurfaceImage **link = &s->images; *link; link = &(*link)->next) {
        SurfaceImage *image = *link;
        if (image->key != key || image->version != version || !image->pooled) continue;
        *link = image->next;
        s->gl->DeleteTextures(2, image->textures);
        free(image);
        return;
    }
}

void rune_surfaces_prune(RuneGLSurfaces *s, const RuneGLSurfaceDraw *draws, size_t count) {
    if (!s) return;
    SurfaceImage **link = &s->images;
    while (*link) {
        SurfaceImage *entry = *link;
        size_t i = 0;
        while (i < count && (entry->key != draws[i].key || draws[i].uniforms[7][0] < 0)) ++i;
        SurfaceImage *current = i < count ? version_for(s, entry->key, draws[i].version) : NULL;
        if (!current || (entry != current && (!entry->pooled || !current->pooled ||
                          entry->width != current->width || entry->height != current->height ||
                          entry->format != current->format))) {
            *link = entry->next;
            s->gl->DeleteTextures(2, entry->textures);
            free(entry);
        } else {
            link = &entry->next;
        }
    }
}

void rune_surfaces_destroy(RuneGLSurfaces *s) {
    if (!s) return;
    rune_surfaces_prune(s, NULL, 0);
#if defined(__ANDROID__)
    rune_gl_ahb_blit_destroy(s->gl, s->ahb);
#endif
    s->gl->DeleteVertexArrays(1, &s->vao);
    s->gl->DeleteProgram(s->program);
    free(s);
}

void *rune_gl_surface_fence(RuneGL *r) {
    const RuneGLAPI *gl = rune_gl_current_api(r);
    return gl ? gl->FenceSync(0x9117 /* GL_SYNC_GPU_COMMANDS_COMPLETE */, 0) : NULL;
}

void *rune_gl_submit_fence(RuneGL *r) {
    const RuneGLAPI *gl = rune_gl_current_api(r);
    void *fence = rune_gl_surface_fence(r);
    if (!fence) return NULL;
    gl->Flush();
    return fence;
}

int rune_gl_surface_wait(RuneGL *r, void *fence, int wait) {
    return rune_gl_sync_wait(rune_gl_current_api(r), fence, wait);
}

int rune_gl_sync_wait(const RuneGLAPI *gl, void *fence, int wait) {
    if (!gl || !fence) return -1;
    const GLenum already = 0x911A, signaled = 0x911C, timed_out = 0x911B;
    for (;;) {
        GLenum result = gl->ClientWaitSync(fence, wait ? 1u /* GL_SYNC_FLUSH_COMMANDS_BIT */ : 0u,
                                           wait ? UINT64_C(100000000) : 0u);
        if (result == already || result == signaled) return 1;
        if (result != timed_out) return -1;
        if (!wait) return 0;
    }
}

void rune_gl_surface_fence_free(RuneGL *r, void *fence) {
    const RuneGLAPI *gl = rune_gl_current_api(r);
    if (gl && fence) gl->DeleteSync(fence);
}

/* Standalone textures for custom GL passes. Context and texture lifetimes are
 * independent of the compositor's revisable upload cache. */
struct RuneGLPlaneContext {
    RuneGLAPI gl;
    RuneGLSurfaces storage;
};

const RuneGLAPI *rune_gl_plane_api(RuneGLPlaneContext *context) {
    return context ? &context->gl : NULL;
}

typedef struct PlaneUploadState {
    GLint active, texture, pbo, alignment, row, pixels, rows;
#if defined(__ANDROID__)
    GLint program, vao, sampler;
#endif
} PlaneUploadState;

static void save_upload_state(const RuneGLAPI *gl, PlaneUploadState *saved) {
    gl->GetIntegerv(0x84E0 /* GL_ACTIVE_TEXTURE */, &saved->active);
    gl->ActiveTexture(GL_TEXTURE0);
    gl->GetIntegerv(0x8069 /* GL_TEXTURE_BINDING_2D */, &saved->texture);
    gl->GetIntegerv(0x88EF /* GL_PIXEL_UNPACK_BUFFER_BINDING */, &saved->pbo);
    gl->GetIntegerv(GL_UNPACK_ALIGNMENT, &saved->alignment);
    gl->GetIntegerv(GL_UNPACK_ROW_LENGTH, &saved->row);
    gl->GetIntegerv(GL_UNPACK_SKIP_PIXELS, &saved->pixels);
    gl->GetIntegerv(GL_UNPACK_SKIP_ROWS, &saved->rows);
#if defined(__ANDROID__)
    gl->GetIntegerv(0x8B8D /* GL_CURRENT_PROGRAM */, &saved->program);
    gl->GetIntegerv(0x85B5 /* GL_VERTEX_ARRAY_BINDING */, &saved->vao);
    gl->GetIntegerv(0x8919 /* GL_SAMPLER_BINDING */, &saved->sampler);
#endif
}

static void restore_upload_state(const RuneGLAPI *gl, const PlaneUploadState *saved) {
    gl->BindBuffer(GL_PIXEL_UNPACK_BUFFER, (GLuint)saved->pbo);
    gl->PixelStorei(GL_UNPACK_ALIGNMENT, saved->alignment);
    gl->PixelStorei(GL_UNPACK_ROW_LENGTH, saved->row);
    gl->PixelStorei(GL_UNPACK_SKIP_PIXELS, saved->pixels);
    gl->PixelStorei(GL_UNPACK_SKIP_ROWS, saved->rows);
#if defined(__ANDROID__)
    gl->UseProgram((GLuint)saved->program);
    gl->BindVertexArray((GLuint)saved->vao);
    gl->BindSampler(0, (GLuint)saved->sampler);
#endif
    gl->BindTexture(GL_TEXTURE_2D, (GLuint)saved->texture);
    gl->ActiveTexture((GLenum)saved->active);
}

RuneGLPlaneContext *rune_gl_planes_create(RuneGLPlaneResolve resolve, char *error, size_t capacity) {
    RuneGLPlaneContext *ctx = calloc(1, sizeof(*ctx));
    if (!ctx) {
        fail(error, capacity, "unable to allocate GL plane context");
        return NULL;
    }
    if (!rune_gl_load_api(&ctx->gl, resolve, error, capacity)) {
        free(ctx);
        return NULL;
    }
    ctx->storage.gl = &ctx->gl;
    ctx->gl.GetIntegerv(GL_MAX_TEXTURE_SIZE, &ctx->storage.max_texture_size);
    if (ctx->storage.max_texture_size < 1) {
        fail(error, capacity, "no current GL context");
        free(ctx);
        return NULL;
    }
    return ctx;
}

int rune_gl_planes_configure(RuneGLPlaneContext *ctx, int es, const char *vs, const char *fs,
                             char *error, size_t capacity) {
    if (!ctx || !vs || !fs) return fail(error, capacity, "invalid surface shader source");
    return configure(&ctx->storage, es, vs, fs, error, capacity);
}

int rune_gl_planes_draw(RuneGLPlaneContext *ctx, float width, float height, float x, float y, int blend,
                        const RuneGLSurfaceDraw *draw, char *error, size_t capacity) {
    if (!ctx || width <= 0 || height <= 0) return fail(error, capacity, "invalid surface viewport");
    return draw_surface(&ctx->storage, width, height, x, y, blend, draw, error, capacity);
}

uint64_t rune_gl_planes_uniform_writes(const RuneGLPlaneContext *ctx) {
    return ctx ? ctx->storage.uniform_writes : 0;
}

void rune_gl_planes_destroy(RuneGLPlaneContext *ctx) {
    if (!ctx) return;
    rune_surfaces_prune(&ctx->storage, NULL, 0);
    if (ctx->storage.program) {
        ctx->gl.DeleteVertexArrays(1, &ctx->storage.vao);
        ctx->gl.DeleteProgram(ctx->storage.program);
    }
#if defined(__ANDROID__)
    rune_gl_ahb_blit_destroy(&ctx->gl, ctx->storage.ahb);
#endif
    free(ctx);
}

void rune_gl_planes_abandon(RuneGLPlaneContext *ctx) {
    if (!ctx) return;
    SurfaceImage *entry = ctx->storage.images;
    while (entry) {
        SurfaceImage *next = entry->next;
        free(entry);
        entry = next;
    }
#if defined(__ANDROID__)
    free(ctx->storage.ahb);
#endif
    free(ctx);
}

int rune_gl_planes_upload(RuneGLPlaneContext *ctx, uint64_t key, int width, int height, int format,
                          const uint8_t *plane0, size_t bytes0, const uint8_t *plane1, size_t bytes1,
                          char *error, size_t capacity) {
    if (!ctx || version_for(&ctx->storage, key, key)) return fail(error, capacity, "invalid GL plane key");
    PlaneUploadState saved;
    save_upload_state(&ctx->gl, &saved);
    int result = rune_surfaces_upload(&ctx->storage, key, key, width, height, format, plane0, bytes0,
                                      plane1, bytes1, NULL, NULL, NULL, error, capacity);
    if (!result) rune_gl_planes_drop(ctx, key);
    restore_upload_state(&ctx->gl, &saved);
    return result;
}

int rune_gl_planes_upload_regions(RuneGLPlaneContext *ctx, uint64_t key, int width, int height,
                            int format, const uint8_t *plane0, size_t bytes0, const uint8_t *plane1,
                            size_t bytes1, RuneGLSurfaceUpdate update, char *error, size_t capacity) {
    if (!ctx || !key || version_for(&ctx->storage, key, key)) return fail(error, capacity, "invalid GL plane key");
    PlaneUploadState saved;
    save_upload_state(&ctx->gl, &saved);
    int result = upload_image(&ctx->storage, key, key, width, height, format, plane0, bytes0,
                              plane1, bytes1, NULL, NULL, NULL, &update, 0, error, capacity);
    if (!result) rune_gl_planes_drop(ctx, key);
    restore_upload_state(&ctx->gl, &saved);
    return result;
}

int rune_gl_planes_copy(RuneGLPlaneContext *ctx, uint64_t key, int width, int height, int format,
                        RuneGLSurfaceCopy packed, RuneGLPlaneCopy pair, void *source, char *error, size_t capacity) {
    if (!ctx || !source || (!!packed == !!pair) || version_for(&ctx->storage, key, key))
        return fail(error, capacity, "invalid GL plane copy");
    PlaneUploadState saved;
    save_upload_state(&ctx->gl, &saved);
    int result = rune_surfaces_upload(&ctx->storage, key, key, width, height, format, NULL, 0, NULL, 0,
                                      packed, pair, source, error, capacity);
    if (!result) rune_gl_planes_drop(ctx, key);
    restore_upload_state(&ctx->gl, &saved);
    return result;
}

#if defined(__linux__)
int rune_gl_planes_external(RuneGLPlaneContext *ctx, uint64_t key, int width, int height,
                            int format, const RuneGLExternalImage *source) {
    if (!ctx || version_for(&ctx->storage, key, key)) return 0;
    PlaneUploadState saved;
    save_upload_state(&ctx->gl, &saved);
    int result = rune_surfaces_import_external(&ctx->storage, key, key, width, height, format, source);
    restore_upload_state(&ctx->gl, &saved);
    return result;
}
#endif

uint32_t rune_gl_planes_texture(RuneGLPlaneContext *ctx, uint64_t key, int plane) {
    SurfaceImage *image = ctx ? version_for(&ctx->storage, key, key) : NULL;
    if (!image || plane < 0 || plane > (is_biplanar(image->format) ? 1 : 0)) return 0;
    return image->textures[plane];
}

void rune_gl_planes_drop(RuneGLPlaneContext *ctx, uint64_t key) {
    if (!ctx) return;
    for (SurfaceImage **link = &ctx->storage.images; *link; link = &(*link)->next) {
        SurfaceImage *image = *link;
        if (image->key != key) continue;
        *link = image->next;
        ctx->gl.DeleteTextures(2, image->textures);
        free(image);
        return;
    }
}

void *rune_gl_planes_submit(RuneGLPlaneContext *ctx) {
    if (!ctx) return NULL;
    void *fence = ctx->gl.FenceSync(0x9117 /* GL_SYNC_GPU_COMMANDS_COMPLETE */, 0);
    if (fence) ctx->gl.Flush();
    else ctx->gl.Finish();
    return fence;
}

int rune_gl_planes_poll(RuneGLPlaneContext *ctx, void *fence, int wait) {
    if (!ctx || !fence) return -1;
    for (;;) {
        GLenum result = ctx->gl.ClientWaitSync(fence, 0, wait ? UINT64_C(100000000) : 0);
        if (result == 0x911B /* GL_TIMEOUT_EXPIRED */) {
            if (wait) continue;
            return 0;
        }
        ctx->gl.DeleteSync(fence);
        if (result == 0x911A || result == 0x911C) return 1;
        ctx->gl.Finish();
        return -1;
    }
}
