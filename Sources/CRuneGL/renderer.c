#include "CRuneGL.h"
#include "gl_api.h"
#include "layers.h"
#include "gl_surface.h"
#include "production.h"
#include "compact_glyph.h"
#include "frame_damage.h"
#include "upload_cooldown.h"

#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { primitive_slots = 9, primitive_floats = 36, instance_ring_slots = 3 };
// The slot order mirrors PinnedPipelineSlot. Reserve distinct sentinels
// for ordinary spans and one-leaf cutouts outside the pinned draw table.
enum { pin_rect_opaque = 8, pin_rect_fast = 9, pin_count = 10,
       draw_general = pin_count, draw_cutout };
#define PRIMITIVE_BYTES (primitive_floats * sizeof(float))

typedef struct {
    GLuint texture;
    int width, height;
    GLenum internal_format;
} Atlas;

typedef struct {
    Atlas *extra;
    size_t count;
} AtlasPages;

typedef struct {
    size_t start, count;
    GLuint glyph;
    RuneGLImageView image;
    int lcd;
    size_t stationary;
} RuneGLPoseRun;

typedef struct {
    RuneGLPoseRun *runs;
    size_t used, capacity, prefix_end, retained_end, total, stationary_count;
    int width, height, srgb, pending, collecting, refused, lcd;
    uint64_t generation;
    const float *projection;
} RuneGLPose;

struct RuneGL {
    RuneGLAPI gl;
    RuneGLFrameDrawStats frame_stats;
    RuneGLLayers *layers;
    RuneGLSurfaces *surfaces;
    RuneGLProduction *production, *outline_program, *lcd_program, *mask_program, *unit_mask_program, *common_program;
    RuneGLProduction *atlas_program;
    const uint32_t *atlas_runs;
    const void *atlas_vertices;
    size_t atlas_run_count, atlas_composites, atlas_vertex_count;
    GLuint atlas_buffer;
    size_t atlas_buffer_bytes;
    int atlas_failed;
    RuneGLBlurAtlasStats atlas_stats;
    RuneGLProduction *cutout_program;
    const uint32_t *cutout_records;
    size_t cutout_count;
    int cutout_failed;
    GLuint outline_texture, dummy_outline_texture;
    int outline_rows, use_outlines, use_lcd, opaque_root;
    GLuint glyph_fill_target, glyph_fill_attached, glyph_fill_buffer;
    size_t glyph_fill_capacity;
    RuneGLFrameSprings springs;
    RuneGLPose pose;
    struct RunePendingLink *subpixel_build;
    struct RunePendingLink *compact_build[3];
    RuneGLProduction *lcd_atlas_program;
    uint64_t lcd_atlas_draws;
    int lcd_atlas_enabled;
    RuneGLCompact compact;
    // Only opt in when the configured shader knows how to decode byte views.
    int plain_image_pages;
    const RuneGLImageView *image_views;
    size_t image_view_count;
    const uint32_t *image_spans;
    const uint8_t *image_replacements;
    size_t image_span_count, image_wide_count;
    RuneGLGlyphObserver glyph_observer;
    void *glyph_user;
    float fade_stops[2];
    float subpixel_geom[16];
    RuneGLEffectHook effect_hook;
    void *effect_user;
    uint32_t effect_scissor[4];
    GLuint program, vao;
    GLuint corner_program, corner_vao, corner_texture, corner_fbo;
    int corner_extent;
    GLuint instance_buffers[instance_ring_slots];
    size_t instance_capacities[instance_ring_slots];
    RuneGLUploadCooldown instance_cooldown[instance_ring_slots];
    RuneGLUploadCooldown fill_cooldown, compact_cooldown;
    size_t last_instance_bytes;
    unsigned instance_slot;
    int instance_slot_orphaned;
    RuneGLInstanceReceipt receipt;
    uint64_t span_generation;
    const uint32_t *instance_spans;
    size_t instance_span_count;
    const uint32_t *page_batches;
    size_t page_batch_count, page_batch_length;
    int page_batches_active;
    const uint32_t *covered_by;
    size_t cover_count;
    int cover_active;
    const RuneGLTileJob *tile_jobs;
    const RuneGLTileRun *tile_runs;
    size_t tile_job_count, tile_run_count;
    int ground_cleared;
    RuneGLProduction *pinned[pin_count];
    uint64_t pinned_draws[pin_count];
    const uint32_t *pinned_runs;
    size_t pinned_count, pinned_length;
    int pinned_active;
    size_t spring_instance_count;
    int reuse_spring_instances;
    RuneDamageHistory damage;
    int damage_enabled, last_damage;
    int damage_external, image_region_changed, glyph_region_changed;
    struct {
        const int32_t *edges;
        const void *previous;
        size_t previous_count;
        int active, count, verified_images, verified_glyphs;
        RuneGLScrollBlit scroll;
        int present_count;
        int32_t present[32];
        const RuneGLDamageRun *runs;
        const int32_t *run_clips;
        size_t run_count, instance_count;
        int supplied_runs, layer_runs, surface_plan;
        uint64_t backdrop_epoch;
    } damage_plan;
    struct {
        RuneGLPassDevice *device;
        RuneGLReadback *kept, *whole;
        int spoil, submitted;
    } loop_check;
    uint32_t frames_since_partial;
    int32_t last_rects[32];
    RuneGLScrollBlit last_scroll;
    GLint viewport_uniform, reference_image_encoded;
    GLint max_texture_size;
    int es, drawing, check_errors, capture_load;
    Atlas glyphs, images;
    GLuint empty_image;
    AtlasPages glyph_pages, image_pages;
};

RuneGLAllocation rune_gl_pinned_backdrops(const RuneGL *r) {
    return rune_layers_pinned_backdrops(r ? r->layers : NULL);
}

RuneGLResources rune_gl_resources(const RuneGL *r) {
    RuneGLResources out = {0};
    if (!r) return out;
    if (r->layers) rune_layers_resources(r->layers, &out);
    if (r->surfaces) rune_surfaces_resources(r->surfaces, &out);
    rune_gl_add_resource(&out.glyphs, (uint64_t)r->glyphs.width * r->glyphs.height);
    rune_gl_add_resource(&out.images, (uint64_t)r->images.width * r->images.height * 4);
    for (size_t i = 1; i < r->glyph_pages.count; ++i) {
        Atlas page = r->glyph_pages.extra[i - 1];
        rune_gl_add_resource(&out.glyphs, (uint64_t)page.width * page.height);
    }
    for (size_t i = 1; i < r->image_pages.count; ++i) {
        Atlas page = r->image_pages.extra[i - 1];
        rune_gl_add_resource(&out.images, (uint64_t)page.width * page.height * 4);
    }
    if (r->empty_image) rune_gl_add_resource(&out.images, 4);
    if (r->dummy_outline_texture) rune_gl_add_resource(&out.outlines, 16);
    if (r->outline_texture) rune_gl_add_resource(&out.outlines, (uint64_t)r->outline_rows * 1024 * 16);
    rune_gl_add_resource(&out.instances, r->atlas_buffer_bytes);
    rune_gl_add_resource(&out.instances, r->glyph_fill_capacity);
    rune_gl_add_resource(&out.instances, r->compact.vertex_capacity * 24);
    rune_gl_add_resource(&out.instances, r->compact.style_capacity * 64);
    for (int i = 0; i < instance_ring_slots; ++i)
        rune_gl_add_resource(&out.instances, r->instance_capacities[i]);
    return out;
}

static int fail(char *error, size_t size, const char *message) {
    if (error && size) snprintf(error, size, "%s", message);
    return 0;
}

static int check_gl(const RuneGLAPI *gl, const char *stage, char *error, size_t size) {
    GLenum code = gl->GetError();
    if (code == GL_NO_ERROR) return 1;
    if (error && size) snprintf(error, size, "%s: GL error 0x%04x", stage, code);
    return 0;
}

int rune_gl_load_api(RuneGLAPI *gl, RuneGLResolve resolve, char *error, size_t size) {
    if (!gl || !resolve) return fail(error, size, "Missing GL resolver");
    gl->frame_stats = NULL;
    /* WGL/GLX/EGL importers return callable addresses, sometimes via a
     * platform library for the GL 1.x symbols. Do not cast through an integer. */
#define RUNE_GL_FN(result, name, params) do { \
    void *address = resolve("gl" #name); \
    if (!address) return fail(error, size, "GL entry point unavailable: gl" #name); \
    _Static_assert(sizeof(gl->name) == sizeof(address), "Unsupported GL function pointer ABI"); \
    memcpy(&gl->name, &address, sizeof(address)); \
} while (0);
#include "gl_functions.inc"
#undef RUNE_GL_FN
#ifdef _WIN32
    // Program binaries remain optional even on a working 4.1 context.
    gl->ProgramBinary = resolve("glProgramBinary");
    gl->GetProgramBinary = resolve("glGetProgramBinary");
    gl->ProgramParameteri = resolve("glProgramParameteri");
#endif
    return 1;
}

#include "program_cache.inc"
#include "image_writer.inc"

struct RunePendingLink {
    GLuint program, vs, fs;
    RuneProgramCacheAttempt cache;
};

static int shader_compiled(const RuneGLAPI *gl, GLenum stage, GLuint shader,
                           char *error, size_t size) {
    GLint success = 0;
    gl->GetShaderiv(shader, GL_COMPILE_STATUS, &success);
    if (!success) {
        char log[2048] = {0};
        gl->GetShaderInfoLog(shader, sizeof(log) - 1, NULL, log);
        if (error && size) snprintf(error, size, "%s shader compilation failed: %s",
                                    stage == GL_VERTEX_SHADER ? "Vertex" : "Fragment", log);
        return 0;
    }
    return 1;
}

static GLuint compile_shader(const RuneGLAPI *gl, GLenum stage, const char *prefix,
                             const char *defines, const char *source, int wait, char *error, size_t size) {
    GLuint shader = gl->CreateShader(stage);
    if (!shader) {
        fail(error, size, "GL could not allocate a shader");
        return 0;
    }
    const GLchar *parts[] = { prefix, defines, source };
    gl->ShaderSource(shader, 3, parts, NULL);
    gl->CompileShader(shader);
    if (wait && !shader_compiled(gl, stage, shader, error, size)) {
        gl->DeleteShader(shader);
        return 0;
    }
    return shader;
}

GLuint rune_gl_program(const RuneGLAPI *gl, int es, const char *vertex,
                       const char *fragment, char *error, size_t size) {
    return rune_gl_program_variant(gl, es, 0, vertex, fragment, error, size);
}

static GLuint link_program(const RuneGLAPI *gl, int es, int variant, const char *vertex,
                           const char *fragment, struct RunePendingLink *pending, char *error, size_t size) {
    const char *classic = es ? "#version 300 es\nprecision highp float;\nprecision highp int;\nprecision highp sampler2D;\n"
                             : "#version 330 core\n";
    const char *dual = es ? "#version 300 es\n#extension GL_EXT_blend_func_extended : require\n"
                            "precision highp float;\nprecision highp int;\nprecision highp sampler2D;\n#define RUNE_OUTLINE_LCD 1\n"
                          : "#version 330 core\n#define RUNE_OUTLINE_LCD 1\n";
    int outline_vertex = variant == RUNE_GL_OUTLINE || variant == RUNE_GL_OUTLINE_LCD ||
                         variant == RUNE_GL_MASK_FILL || variant == RUNE_GL_PINNED_OUTLINE;
    const char *defines = outline_vertex ? "#define RUNE_OUTLINE_VERTEX 1\n" : "";
    const char *fragment_prefix = (variant == RUNE_GL_OUTLINE_LCD || variant == RUNE_GL_LCD_ATLAS) ? dual : classic;
    RuneProgramCacheAttempt attempt = {0};
    GLuint cached = program_cache_begin(gl, &attempt, es, variant, classic, defines, vertex,
                                        fragment_prefix, fragment);
    if (cached) return cached;
    GLuint vs = compile_shader(gl, GL_VERTEX_SHADER, classic, defines, vertex, !pending, error, size);
    if (!vs) {
        program_cache_finish(gl, &attempt, 0);
        return 0;
    }
    GLuint fs = compile_shader(gl, GL_FRAGMENT_SHADER, fragment_prefix, "", fragment, !pending, error, size);
    if (!fs) {
        program_cache_finish(gl, &attempt, 0);
        gl->DeleteShader(vs);
        return 0;
    }
    GLuint program = gl->CreateProgram();
    if (program) {
        program_cache_mark(gl, &attempt, program);
        gl->AttachShader(program, vs);
        gl->AttachShader(program, fs);
        gl->LinkProgram(program);
        if (pending) {
            // The attached shader names live until the link is harvested
            // or the program is released, including loss/abandon teardown.
            gl->DeleteShader(vs);
            gl->DeleteShader(fs);
            *pending = (struct RunePendingLink){program, vs, fs, attempt};
            gl->Flush();
            return 0;
        }
        /* A linked executable owns its code. Release the source modules
         * before retaining the program or extracting its binary. */
        gl->DetachShader(program, vs);
        gl->DetachShader(program, fs);
        GLint linked = 0;
        gl->GetProgramiv(program, GL_LINK_STATUS, &linked);
        if (!linked) {
            char log[2048] = {0};
            gl->GetProgramInfoLog(program, sizeof(log) - 1, NULL, log);
            if (error && size) snprintf(error, size, "GL program linking failed: %s", log);
            gl->DeleteProgram(program);
            program = 0;
        }
    } else {
        fail(error, size, "GL could not allocate a program");
    }
    gl->DeleteShader(vs);
    gl->DeleteShader(fs);
    program_cache_finish(gl, &attempt, program);
    return program;
}

GLuint rune_gl_program_variant(const RuneGLAPI *gl, int es, int variant, const char *vertex,
                               const char *fragment, char *error, size_t size) {
    return link_program(gl, es, variant, vertex, fragment, NULL, error, size);
}

void rune_gl_reset_frame_draw_stats(RuneGL *r) {
    if (!r) return;
    r->frame_stats = (RuneGLFrameDrawStats){0};
    r->gl.frame_stats = &r->frame_stats;
}

RuneGLFrameDrawStats rune_gl_take_frame_draw_stats(RuneGL *r) {
    RuneGLFrameDrawStats result = {0};
    if (r && r->gl.frame_stats) {
        result = r->frame_stats;
        r->gl.frame_stats = NULL;
    }
    return result;
}

const RuneGLAPI *rune_gl_current_api(const RuneGL *r) { return r ? &r->gl : NULL; }

const char *rune_gl_renderer(const RuneGL *r) { return (const char *)r->gl.GetString(GL_RENDERER); }
const char *rune_gl_vendor(const RuneGL *r) { return (const char *)r->gl.GetString(GL_VENDOR); }
const char *rune_gl_version(const RuneGL *r) { return (const char *)r->gl.GetString(GL_VERSION); }

static uint32_t device_limit(const RuneGL *r, GLenum token) {
    GLint value = 0;
    r->gl.GetIntegerv(token, &value);
    return value > 0 ? (uint32_t)value : 0;
}

static uint32_t stage_limit(const RuneGL *r, GLenum vertex, GLenum fragment) {
    uint32_t a = device_limit(r, vertex), b = device_limit(r, fragment);
    return a < b ? a : b;
}

RuneGLDeviceLimits rune_gl_device_limits(const RuneGL *r) {
    RuneGLDeviceLimits out = {0};
    if (!r) return out;
    uint32_t version = 10 * device_limit(r, GL_MAJOR_VERSION) + device_limit(r, GL_MINOR_VERSION);
    out.texture_2d = (uint32_t)r->max_texture_size;
    out.texture_3d = device_limit(r, 0x8073); /* MAX_3D_TEXTURE_SIZE */
    out.array_layers = device_limit(r, 0x88ff); /* MAX_ARRAY_TEXTURE_LAYERS */
    out.vertex_attributes = device_limit(r, 0x8869); /* MAX_VERTEX_ATTRIBS */
    out.color_attachments = stage_limit(r, 0x8cdf, 0x8824); /* MAX_COLOR_ATTACHMENTS, MAX_DRAW_BUFFERS */
    out.sampled_textures = stage_limit(r, 0x8b4c, 0x8872); /* MAX_{VERTEX_,}TEXTURE_IMAGE_UNITS */
    out.uniform_blocks = stage_limit(r, 0x8a2b, 0x8a2d); /* MAX_{VERTEX,FRAGMENT}_UNIFORM_BLOCKS */
    out.uniform_size = device_limit(r, 0x8a30); /* MAX_UNIFORM_BLOCK_SIZE */
    out.uniform_alignment = device_limit(r, GL_UNIFORM_BUFFER_OFFSET_ALIGNMENT);
    if ((r->es && version >= 31) || (!r->es && version >= 43)) {
        out.storage_blocks = stage_limit(r, 0x90d6, 0x90da); /* MAX_{VERTEX,FRAGMENT}_SHADER_STORAGE_BLOCKS */
        out.storage_images = stage_limit(r, 0x90ca, 0x90ce); /* MAX_{VERTEX,FRAGMENT}_IMAGE_UNIFORMS */
        out.storage_size = device_limit(r, 0x90de); /* MAX_SHADER_STORAGE_BLOCK_SIZE */
        out.storage_alignment = device_limit(r, 0x90df); /* SHADER_STORAGE_BUFFER_OFFSET_ALIGNMENT */
        out.workgroup_size = device_limit(r, 0x90eb); /* MAX_COMPUTE_WORK_GROUP_INVOCATIONS */
        out.workgroup_memory = device_limit(r, 0x8262); /* MAX_COMPUTE_SHARED_MEMORY_SIZE */
    }
    return out;
}

static void set_atlas_params(const RuneGLAPI *gl, Atlas *atlas) {
    gl->GenTextures(1, &atlas->texture);
    gl->BindTexture(GL_TEXTURE_2D, atlas->texture);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
}

RuneGL *rune_gl_create_device(RuneGLResolve resolve, const char *fullscreen, const char *layer,
                              char *error, size_t size) {
    if (!resolve || !fullscreen || !layer) {
        fail(error, size, "Missing GL resolver or shader source");
        return NULL;
    }
    RuneGL *r = calloc(1, sizeof(*r));
    if (!r) {
        fail(error, size, "Unable to allocate GL renderer");
        return NULL;
    }
    r->last_damage = -1;
    const char *check_env = getenv("RUNE_GL_CHECK_ERRORS");
    r->check_errors = check_env && strcmp(check_env, "1") == 0;
    RuneGLAPI *gl = &r->gl;
    if (!rune_gl_load_api(gl, resolve, error, size)) {
        free(r);
        return NULL;
    }
    const char *version = rune_gl_version(r);
    if (!version) {
        fail(error, size, "No current GL context");
        goto failure;
    }
    r->es = strncmp(version, "OpenGL ES", 9) == 0;
    GLint major = 0, minor = 0;
    gl->GetIntegerv(GL_MAJOR_VERSION, &major);
    gl->GetIntegerv(GL_MINOR_VERSION, &minor);
    if (major < 3 || (major == 3 && !r->es && minor < 3)) {
        if (error && size) snprintf(error, size, "Rune requires OpenGL 3.3 or GLES 3.0; current version: %s", version);
        goto failure;
    }
    gl->GetIntegerv(GL_MAX_TEXTURE_SIZE, &r->max_texture_size);
    gl->GenBuffers(instance_ring_slots, r->instance_buffers);
    set_atlas_params(gl, &r->glyphs);
    set_atlas_params(gl, &r->images);
    r->layers = rune_layers_create(gl, r->es, fullscreen, layer, error, size);
    if (!r->layers || !check_gl(gl, "Creating Rune renderer", error, size)) goto failure;
    return r;

failure:
    rune_gl_destroy(r);
    return NULL;
}

int rune_gl_configure_present(RuneGL *r, const char *fullscreen, const char *fragment,
                              char *error, size_t capacity) {
    if (!r || r->drawing || !fullscreen || !fragment) return fail(error, capacity, "Invalid Rune presentation pipeline");
    return rune_layers_configure_present(r->layers, fullscreen, fragment, error, capacity);
}

int rune_gl_configure_reference_blur(RuneGL *r, const char *fullscreen, const char *fragment,
                                     char *error, size_t size) {
    if (!r || r->drawing || !fullscreen || !fragment) return fail(error, size, "Invalid Rune backdrop blur configuration");
    return rune_layers_configure_blur(r->layers, fullscreen, fragment, error, size);
}

int rune_gl_configure_reference(RuneGL *r, const char *vertex, const char *fragment,
                                char *error, size_t size) {
    if (!r || !vertex || !fragment) return fail(error, size, "Missing Rune reference shader");
    if (r->drawing) return fail(error, size, "Cannot replace Rune reference shaders during a frame");
    const RuneGLAPI *gl = &r->gl;
    GLuint program = rune_gl_program(gl, r->es, vertex, fragment, error, size);
    if (!program) return 0;
    GLint viewport = gl->GetUniformLocation(program, "uViewport");
    GLint glyph = gl->GetUniformLocation(program, "uGlyphAtlas");
    GLint image = gl->GetUniformLocation(program, "uImageAtlas");
    if (viewport < 0 || glyph < 0 || image < 0) {
        gl->DeleteProgram(program);
        return fail(error, size, "Rune primitive shader is missing viewport or atlas uniforms");
    }
    gl->UseProgram(program);
    gl->Uniform1i(glyph, 0);
    gl->Uniform1i(image, 1);
    GLuint vao = 0;
    gl->GenVertexArrays(1, &vao);
    gl->BindVertexArray(vao);
    for (GLuint slot = 0; slot < primitive_slots; slot++) {
        gl->EnableVertexAttribArray(slot);
        gl->VertexAttribDivisor(slot, 1);
    }
    if (!check_gl(gl, "Creating Rune reference pipeline", error, size)) {
        gl->DeleteVertexArrays(1, &vao);
        gl->DeleteProgram(program);
        return 0;
    }
    if (r->vao) gl->DeleteVertexArrays(1, &r->vao);
    if (r->program) gl->DeleteProgram(r->program);
    r->vao = vao;
    r->program = program;
    r->viewport_uniform = viewport;
    r->reference_image_encoded = gl->GetUniformLocation(program, "uImageEncoded");
    return 1;
}

RuneGL *rune_gl_create(RuneGLResolve resolve, const char *vertex, const char *fragment,
                       const char *fullscreen, const char *layer, char *error, size_t size) {
    if (!vertex || !fragment) {
        fail(error, size, "Missing GL resolver or shader source");
        return NULL;
    }
    RuneGL *r = rune_gl_create_device(resolve, fullscreen, layer, error, size);
    if (r && !rune_gl_configure_reference(r, vertex, fragment, error, size)) {
        rune_gl_destroy(r);
        return NULL;
    }
    return r;
}

void rune_gl_set_effect_hook(RuneGL *r, RuneGLEffectHook hook, void *user) {
    if (!r) return;
    r->effect_hook = hook;
    r->effect_user = user;
}

uint32_t rune_gl_draw_framebuffer(const RuneGL *r) {
    GLint framebuffer = 0;
    r->gl.GetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &framebuffer);
    return (uint32_t)framebuffer;
}

void rune_gl_bind_draw_framebuffer(RuneGL *r, uint32_t framebuffer) {
    r->gl.BindFramebuffer(GL_DRAW_FRAMEBUFFER, framebuffer);
}

int rune_gl_compositor_write_buffer(RuneGL *r, RuneGLResolve resolve, uint32_t buffer,
                                    size_t offset, const void *bytes, size_t length) {
    if (!r || !resolve || !buffer || !bytes || !length || length > PTRDIFF_MAX ||
        offset > PTRDIFF_MAX - length) return 0;

    /* GL 3.1 / ES 3.0: using COPY_WRITE preserves array and VAO element bindings. */
    typedef GLboolean (RUNE_GL_CALL *IsBuffer)(GLuint);
    typedef void (RUNE_GL_CALL *BufferSize)(GLenum, GLenum, int64_t *);
    const GLenum copy_write = 0x8f37, buffer_size = 0x8764, mapped = 0x88bc;
    IsBuffer is_buffer = (IsBuffer)resolve("glIsBuffer");
    BufferSize query = (BufferSize)resolve("glGetBufferParameteri64v");
    if (!is_buffer || !query || !is_buffer(buffer)) return 0;
    GLint previous = 0;
    int64_t available = 0, is_mapped = 0;
    r->gl.GetIntegerv(copy_write, &previous);
    r->gl.BindBuffer(copy_write, buffer);
    query(copy_write, buffer_size, &available);
    query(copy_write, mapped, &is_mapped);
    int ok = !is_mapped && available >= (int64_t)(offset + length);
    if (ok) r->gl.BufferSubData(copy_write, (GLintptr)offset, (GLsizeiptr)length, bytes);
    r->gl.BindBuffer(copy_write, (GLuint)previous);
    return ok;
}

void rune_gl_capture_target(RuneGL *r, int active, int floating, int straight) {
    if (r && !r->drawing) rune_layers_capture(r->layers, active, floating, straight);
}

void rune_gl_capture_load(RuneGL *r, int load) {
    if (r && !r->drawing) r->capture_load = load != 0;
}

int rune_gl_configure_surfaces(RuneGL *r, const char *vertex, const char *fragment,
                               char *error, size_t size) {
    if (!r || !vertex || !fragment) return fail(error, size, "Missing Rune surface shader");
    if (r->drawing) return fail(error, size, "Cannot replace Rune surface shaders during a frame");
    RuneGLSurfaces *surfaces = rune_surfaces_create(&r->gl, r->es, vertex, fragment, error, size);
    if (!surfaces) return 0;
    if (r->surfaces) rune_surfaces_destroy(r->surfaces);
    r->surfaces = surfaces;
    return 1;
}

int rune_gl_surface_upload(RuneGL *r, uint64_t key, uint64_t version, int width, int height,
                           int format, const uint8_t *plane0, size_t bytes0,
                           const uint8_t *plane1, size_t bytes1, char *error, size_t size) {
    if (!r || !r->surfaces) return fail(error, size, "Rune surface shaders are not configured");
    if (r->drawing) return fail(error, size, "Cannot replace Rune surface contents during a frame");
    return rune_surfaces_upload(r->surfaces, key, version, width, height, format, plane0, bytes0,
                                plane1, bytes1, NULL, NULL, NULL, error, size);
}

void rune_gl_surface_trim_slot(RuneGL *r, uint64_t key, uint64_t version) {
    if (r && !r->drawing) rune_surfaces_trim_slot(r->surfaces, key, version);
}

int rune_gl_surface_upload_regions(RuneGL *r, uint64_t key, uint64_t version, int width, int height,
                            int format, const uint8_t *plane0, size_t bytes0, const uint8_t *plane1,
                            size_t bytes1, RuneGLSurfaceUpdate update, char *error, size_t capacity) {
    if (!r || !r->surfaces) return fail(error, capacity, "Rune surface shaders are not configured");
    if (r->drawing) return fail(error, capacity, "Cannot replace Rune surface contents during a frame");
    return rune_surfaces_upload_regions(r->surfaces, key, version, width, height, format, plane0, bytes0,
                                        plane1, bytes1, update, error, capacity);
}

int rune_gl_surface_copy_rgba(RuneGL *r, uint64_t key, uint64_t version, int width, int height,
                              RuneGLSurfaceCopy copy, void *source, char *error, size_t size) {
    if (!r || !r->surfaces || r->drawing || !copy || !source)
        return fail(error, size, "Cannot import a native texture during a frame or without a configured surface renderer");
    return rune_surfaces_upload(r->surfaces, key, version, width, height, 3, NULL, 0, NULL, 0, copy, NULL, source, error, size);
}

#if defined(__linux__)
int rune_gl_surface_import_external(RuneGL *r, uint64_t key, uint64_t version, int width, int height,
                                    int format, const RuneGLExternalImage *source) {
    if (!r || !r->surfaces || r->drawing || !source) return 0;
    return rune_surfaces_import_external(r->surfaces, key, version, width, height, format, source);
}
#endif

int rune_gl_surface_copy_planes(RuneGL *r, uint64_t key, uint64_t version, int width, int height, int format,
                                RuneGLSurfaceCopy packed, RuneGLPlaneCopy pair, void *source,
                                char *error, size_t size) {
    if (!r || !r->surfaces || r->drawing || !source || (!!packed == !!pair))
        return fail(error, size, "Invalid native texture copy");
    return rune_surfaces_upload(r->surfaces, key, version, width, height, format, NULL, 0, NULL, 0,
                                packed, pair, source, error, size);
}

int rune_gl_surface_copy_nv12(RuneGL *r, uint64_t key, uint64_t version, int width, int height,
                              int format, RuneGLPlaneCopy copy, void *source, char *error, size_t size) {
    if (!r || !r->surfaces || r->drawing || !copy || !source || (format != 1 && format != 2))
        return fail(error, size, "Invalid planar surface import");
    return rune_surfaces_upload(r->surfaces, key, version, width, height, format, NULL, 0, NULL, 0,
                                NULL, copy, source, error, size);
}

static void destroy_pinned(RuneGL *r) {
    rune_layers_unpin(r->layers);
    for (unsigned i = 0; i < pin_count; ++i) {
        rune_production_destroy(r->pinned[i]);
        r->pinned[i] = NULL;
        r->pinned_draws[i] = 0;
    }
    r->pinned_runs = NULL;
    r->pinned_count = r->pinned_length = 0;
    r->pinned_active = 0;
}

int rune_gl_configure_frame(RuneGL *r, const char *vertex, const char *fragment,
                            const char *fullscreen, const char *blur, char *error, size_t size) {
    if (!r || !vertex || !fragment || !fullscreen || !blur) return fail(error, size, "Missing Rune frame shader");
    if (r->drawing) return fail(error, size, "Cannot replace Rune frame shaders during a frame");
    RuneGLProduction *production = rune_production_create(&r->gl, r->es, 0, vertex, fragment, error, size);
    if (!production) return 0;
    int blur_ready = rune_layers_configure_blur(r->layers, fullscreen, blur, error, size);
    if (r->production) rune_production_destroy(r->production);
    destroy_pinned(r);
    r->production = production;
    r->plain_image_pages = strstr(fragment, "#define RUNE_PLAIN_IMAGE_PAGES") != NULL;
    rune_production_destroy(r->common_program);
    rune_production_destroy(r->atlas_program);
    r->atlas_program = NULL;
    r->atlas_failed = 0;
    if (r->atlas_buffer) r->gl.DeleteBuffers(1, &r->atlas_buffer);
    r->atlas_buffer = 0; r->atlas_buffer_bytes = 0;
    rune_production_destroy(r->cutout_program);
    r->cutout_program = NULL;
    r->cutout_failed = 0;
    rune_gl_cancel_compact(r);
    rune_compact_destroy(&r->gl, &r->compact);
    rune_production_destroy(r->lcd_atlas_program);
    r->lcd_atlas_program = NULL;
    r->lcd_atlas_draws = 0;
    r->common_program = NULL;
    rune_gl_enable_frame_damage(r, 0);
    return blur_ready ? 1 : 2;
}

int rune_gl_frame_plain_images(const RuneGL *r) {
    return r && r->plain_image_pages;
}

static int replace_program(RuneGL *r, RuneGLProduction **slot, int variant, const char *vertex,
                           const char *fragment, char *error, size_t size) {
    RuneGLProduction *p = rune_production_create(&r->gl, r->es, variant, vertex, fragment, error, size);
    if (!p) return 0;
    rune_production_destroy(*slot);
    *slot = p;
    r->damage.valid = 0;
    return 1;
}

int rune_gl_pin_frame(RuneGL *r, unsigned slot, const char *vertex, const char *fragment,
                      char *error, size_t capacity) {
    if (!r || !r->production || r->drawing || slot >= pin_count || !vertex || !fragment)
        return fail(error, capacity, "Invalid Rune pinned pipeline slot");
    // A layer consumes its own fullscreen vertex stream and samplers.
    if (slot == 6) {
        if (!rune_layers_pin(r->layers, vertex, fragment, error, capacity)) return 0;
        r->damage.valid = 0;
        return 1;
    }
    const int variant = slot == 2 ? RUNE_GL_PINNED_OUTLINE : RUNE_GL_PINNED;
    return replace_program(r, &r->pinned[slot], variant, vertex, fragment, error, capacity);
}

uint64_t rune_gl_pinned_draws(const RuneGL *r, unsigned slot) {
    if (r && slot == 6) return rune_layers_pinned_draws(r->layers);
    return r && slot < pin_count ? r->pinned_draws[slot] : 0;
}

void rune_gl_pinned_layer(RuneGL *r, int enabled) {
    if (r && !r->drawing) rune_layers_enable_pin(r->layers, enabled);
}

int rune_gl_pinned_runs(RuneGL *r, const uint32_t *runs, size_t count, size_t length) {
    if (!r || r->drawing) return 0;
    r->pinned_active = 0;
    r->pinned_runs = NULL;
    r->pinned_count = r->pinned_length = 0;
    if (!count) return 1;
    if (!runs || count > length || length > INT_MAX || count > PTRDIFF_MAX / 16) return 0;
    uint32_t previous = 0;
    for (size_t i = 0; i < count; ++i) {
        const uint32_t *span = runs + 4*i;
        if (span[0] < previous || span[1] <= span[0] || span[1] > length ||
            span[2] >= pin_count || !r->pinned[span[2]]) return 0;
        previous = span[1];
    }
    r->pinned_runs = runs;
    r->pinned_count = count;
    r->pinned_length = length;
    return 1;
}

// Probe lazily. A failed specialization simply leaves all original
// layer markers in the ordinary offscreen path until shaders are reloaded.
int rune_gl_prepare_blur_atlas(RuneGL *r, const char *vertex, const char *fragment) {
    if (!r || !r->production || r->drawing || r->atlas_failed) return -1;
    if (r->atlas_program) return 1;
    if (!vertex || !fragment) return 0;
    char error[512] = {0};
    r->atlas_program = rune_production_create(&r->gl, r->es, RUNE_GL_PINNED,
                                              vertex, fragment, error, sizeof(error));
    if (!r->atlas_program) r->atlas_failed = 1;
    return r->atlas_program ? 1 : -1;
}

void rune_gl_frame_blur_atlas(RuneGL *r, const uint32_t *runs, size_t count, size_t first_composite,
                              const void *vertices, size_t vertex_count) {
    if (!r || r->drawing) return;
    r->atlas_runs = runs;
    r->atlas_vertices = vertices;
    r->atlas_composites = first_composite;
    r->atlas_vertex_count = vertex_count;
    r->atlas_run_count = r->atlas_program && runs && vertices && count <= SIZE_MAX / 48 &&
        count <= UINT32_MAX && first_composite < count && vertex_count <= INT_MAX &&
        vertex_count <= PTRDIFF_MAX / 128 ? count : 0;
}

size_t rune_gl_linked_program_count(const RuneGL *r) {
    if (!r) return 0;
    size_t programs = rune_layers_program_count(r->layers)
        + (r->surfaces != NULL) + (r->program != 0) + (r->corner_program != 0)
        + (r->production != NULL) + (r->outline_program != NULL) + (r->lcd_program != NULL)
        + (r->mask_program != NULL) + (r->unit_mask_program != NULL) + (r->common_program != NULL)
        + (r->atlas_program != NULL) + (r->cutout_program != NULL) + (r->lcd_atlas_program != NULL)
        + (r->compact.gray.program != 0) + (r->compact.lcd.program != 0);
    for (unsigned i = 0; i < pin_count; ++i) programs += r->pinned[i] != NULL;
    return programs;
}

size_t rune_gl_layer_cpu_bytes(const RuneGL *renderer) {
    return renderer ? rune_layers_cpu_bytes(renderer->layers) + renderer->pose.capacity * sizeof(RuneGLPoseRun) : 0;
}

RuneGLBlurAtlasStats rune_gl_blur_atlas_stats(const RuneGL *r) {
    return r ? r->atlas_stats : (RuneGLBlurAtlasStats){0};
}

int rune_gl_prepare_cutout(RuneGL *r, const char *vertex, const char *fragment) {
    if (!r || !r->production || r->drawing || r->cutout_failed) return -1;
    if (r->cutout_program) return 1;
    if (!vertex || !fragment) return 0;
    char error[512] = {0};
    r->cutout_program = rune_production_create(&r->gl, r->es, RUNE_GL_INLINE_CUTOUT,
                                               vertex, fragment, error, sizeof(error));
    if (!r->cutout_program) r->cutout_failed = 1;
    return r->cutout_program ? 1 : -1;
}

void rune_gl_frame_cutouts(RuneGL *r, const uint32_t *records, size_t count) {
    if (!r || r->drawing) return;
    r->cutout_records = records;
    r->cutout_count = records && r->cutout_program && count <= SIZE_MAX / 128 ? count : 0;
}

int rune_gl_configure_common_frame(RuneGL *r, const char *vertex, const char *fragment, char *error, size_t size) {
    if (!r || r->drawing || !r->production || !vertex || !fragment) return fail(error, size, "Invalid Rune common paint pipeline");
    return replace_program(r, &r->common_program, RUNE_GL_COMMON, vertex, fragment, error, size);
}

int rune_gl_configure_mask_fill(RuneGL *r, const char *vertex, const char *fragment, int unit_windfoil, char *error, size_t size) {
    if (!r || r->drawing || !vertex || !fragment) return fail(error, size, "Invalid Rune glyph mask pipeline");
    return replace_program(r, unit_windfoil ? &r->unit_mask_program : &r->mask_program, RUNE_GL_MASK_FILL, vertex, fragment, error, size);
}

int rune_gl_outline_eligible(const RuneGL *r) {
    return r && !r->drawing && !r->springs.tracks;
}

static int supports_dual_source(const RuneGL *r) {
#ifdef _WIN32
    // This WGL release accepts dual-output programs, then drops draws that use source 1.
    const char *vendor = rune_gl_vendor(r), *version = rune_gl_version(r);
    if (vendor && version && strcmp(vendor, "Parallels and Apple") == 0 &&
        strcmp(version, "3.3 - Build 27.0.3") == 0) return 0;
#endif
    // wgpu's GL adapter requires the blend extension on both desktop GL and ES.
    GLint count = 0;
    r->gl.GetIntegerv(GL_NUM_EXTENSIONS, &count);
    for (GLint i = 0; i < count; ++i) {
        const char *name = (const char *)r->gl.GetStringi(GL_EXTENSIONS, (GLuint)i);
        if (name && (strcmp(name, "GL_EXT_blend_func_extended") == 0 ||
                     (!r->es && strcmp(name, "GL_ARB_blend_func_extended") == 0))) {
            GLint buffers = 0;
            r->gl.GetIntegerv(GL_MAX_DUAL_SOURCE_DRAW_BUFFERS, &buffers);
            return buffers > 0;
        }
    }
    return 0;
}

static int parallel_link_available(const RuneGLAPI *gl) {
    GLint count = 0;
    gl->GetIntegerv(GL_NUM_EXTENSIONS, &count);
    for (GLint i = 0; i < count; ++i) {
        const char *extension = (const char *)gl->GetStringi(GL_EXTENSIONS, (GLuint)i);
        if (extension && (strcmp(extension, "GL_KHR_parallel_shader_compile") == 0 ||
                          strcmp(extension, "GL_ARB_parallel_shader_compile") == 0)) return 1;
    }
    return 0;
}

static void cancel_shader_link(RuneGL *r, struct RunePendingLink **slot) {
    struct RunePendingLink *pending = *slot;
    if (!pending) return;
    *slot = NULL;
    program_cache_finish(&r->gl, &pending->cache, 0);
    if (pending->program) r->gl.DeleteProgram(pending->program);
    free(pending);
}

void rune_gl_cancel_subpixel(RuneGL *r) {
    if (r) cancel_shader_link(r, &r->subpixel_build);
}

void rune_gl_cancel_compact(RuneGL *r) {
    if (!r) return;
    cancel_shader_link(r, &r->compact_build[0]);
    cancel_shader_link(r, &r->compact_build[1]);
    cancel_shader_link(r, &r->compact_build[2]);
}

/* All GL operations, including binary-cache publication, remain on this
 * context's owner. Query link success only once completion is guaranteed. */
static int poll_shader_link(RuneGL *r, struct RunePendingLink **slot, int variant,
                            const char *vertex, const char *fragment, int wait,
                            GLuint *out, char *error, size_t size) {
    const RuneGLAPI *gl = &r->gl;
    if (!*slot) {
        if (!vertex || !fragment) return fail(error, size, "No pending graphics program");
        if ((variant == RUNE_GL_OUTLINE_LCD || variant == RUNE_GL_LCD_ATLAS) && !supports_dual_source(r))
            return fail(error, size, "Dual-source text blending is unavailable");
        if (wait || !parallel_link_available(gl)) {
            *out = rune_gl_program_variant(gl, r->es, variant, vertex, fragment, error, size);
            return *out != 0;
        }
        struct RunePendingLink *pending = calloc(1, sizeof(*pending));
        if (!pending) return fail(error, size, "Unable to allocate a graphics program build");
        *out = link_program(gl, r->es, variant, vertex, fragment, pending, error, size);
        if (pending->program) {
            *slot = pending;
            return 2;
        }
        free(pending);
        return *out != 0;
    }
    struct RunePendingLink *pending = *slot;
    if (!wait) {
        GLint complete = 0;
        gl->GetProgramiv(pending->program, 0x91B1 /* COMPLETION_STATUS_KHR */, &complete);
        if (!complete) return 2;
    }
    if (!shader_compiled(gl, GL_VERTEX_SHADER, pending->vs, error, size) ||
        !shader_compiled(gl, GL_FRAGMENT_SHADER, pending->fs, error, size)) {
        cancel_shader_link(r, slot);
        return 0;
    }
    GLint linked = 0;
    gl->GetProgramiv(pending->program, GL_LINK_STATUS, &linked);
    if (!linked) {
        char log[2048] = {0};
        gl->GetProgramInfoLog(pending->program, sizeof(log) - 1, NULL, log);
        if (error && size) snprintf(error, size, "GL program linking failed: %s", log);
        cancel_shader_link(r, slot);
        return 0;
    }
    *out = pending->program;
    gl->DetachShader(*out, pending->vs);
    gl->DetachShader(*out, pending->fs);
    program_cache_finish(gl, &pending->cache, *out);
    free(pending);
    *slot = NULL;
    return 1;
}

int rune_gl_compile_subpixel(RuneGL *r, const char *vertex, const char *fragment, int wait,
                             char *error, size_t size) {
    if (!r || r->drawing) return fail(error, size, "Invalid Rune subpixel pipeline");
    const RuneGLAPI *gl = &r->gl;
    GLuint program = 0;
    int status = poll_shader_link(r, &r->subpixel_build, RUNE_GL_OUTLINE_LCD, vertex, fragment,
                                  wait, &program, error, size);
    if (status != 1) return status;
    RuneGLProduction *prepared = rune_production_adopt(gl, program, RUNE_GL_OUTLINE_LCD, error, size);
    if (!prepared) return 0;
    rune_production_destroy(r->lcd_program);
    r->lcd_program = prepared;
    r->damage.valid = 0;
    return 1;
}

int rune_gl_configure_outline(RuneGL *r, const char *vertex, const char *fragment, int lcd,
                              char *error, size_t size) {
    if (!r || r->drawing || !vertex || !fragment) return fail(error, size, "Invalid Rune outline pipeline");
    if (lcd && !supports_dual_source(r)) return fail(error, size, "Dual-source text blending is unavailable");
    rune_gl_cancel_subpixel(r);
    RuneGLProduction **slot = lcd ? &r->lcd_program : &r->outline_program;
    return replace_program(r, slot, lcd ? RUNE_GL_OUTLINE_LCD : RUNE_GL_OUTLINE, vertex, fragment, error, size);
}

void rune_gl_select_outline(RuneGL *r, int active, int lcd) {
    if (!r || r->drawing) return;
    int outlines = active && r->outline_program && (r->outline_texture || lcd);
    int dual = outlines && lcd && r->lcd_program;
    if (r->use_outlines != outlines || r->use_lcd != dual) r->damage.valid = 0;
    r->use_outlines = outlines;
    r->use_lcd = dual;
}

void rune_gl_loop_check_arm(RuneGL *r, RuneGLPassDevice *device, RuneGLReadback *kept,
                            RuneGLReadback *whole, int spoil) {
    if (!r || r->drawing || !device || !kept || !whole) return;
    r->loop_check.device = device;
    r->loop_check.kept = kept;
    r->loop_check.whole = whole;
    r->loop_check.spoil = spoil;
    r->loop_check.submitted = 0;
}

int rune_gl_loop_check_end(RuneGL *r) {
    if (!r || r->drawing) return 0;
    int submitted = r->loop_check.submitted;
    memset(&r->loop_check, 0, sizeof r->loop_check);
    return submitted;
}

void rune_gl_enable_frame_damage(RuneGL *r, int enable) {
    if (!r || r->drawing) return;
    const char *whole = getenv("RUNE_WHOLE_FRAMES");
    r->damage_enabled = enable && !(whole && strcmp(whole, "1") == 0);
    if (!r->damage_enabled) rune_damage_release(&r->damage);
    r->last_damage = -1;
}

void rune_gl_frame_damage_plan(RuneGL *r, const int32_t *edges, int count,
                               const void *previous, size_t previous_count, int verified_images) {
    if (!r || r->drawing) return;
    memset(&r->damage_plan, 0, sizeof r->damage_plan);
    r->damage_plan.active = 1;
    r->damage_plan.edges = edges;
    r->damage_plan.count = count;
    r->damage_plan.previous = previous;
    r->damage_plan.previous_count = previous_count;
    r->damage_plan.verified_images = verified_images;
}

void rune_gl_frame_damage_glyphs(RuneGL *r) {
    if (r && !r->drawing && r->damage_plan.active && r->damage_plan.count > 0)
        r->damage_plan.verified_glyphs = 1;
}

void rune_gl_frame_damage_surfaces(RuneGL *r, int replay) {
    if (r && !r->drawing && r->damage_plan.active)
        r->damage_plan.surface_plan = replay ? 2 : 1;
}

int rune_gl_last_scroll_blit(const RuneGL *r, RuneGLScrollBlit *out) {
    if (!r || !out || r->last_damage <= 0 || !r->last_scroll.width) return 0;
    *out = r->last_scroll;
    return 1;
}

void rune_gl_frame_damage_scroll(RuneGL *r, RuneGLScrollBlit blit,
                                 const int32_t *present, int present_count) {
    if (!r || r->drawing || !r->damage_plan.active || r->damage_plan.count < 1) return;
    if (!present || present_count < 1 || present_count > 8) {
        r->damage_plan.count = -1;
        return;
    }
    r->damage_plan.scroll = blit;
    r->damage_plan.present_count = present_count;
    memcpy(r->damage_plan.present, present, sizeof(int32_t) * 4 * (size_t)present_count);
}

void rune_gl_frame_damage_layers(RuneGL *r) {
    if (r && !r->drawing && r->damage_plan.active) r->damage_plan.layer_runs = 1;
}

void rune_gl_frame_damage_backdrop(RuneGL *r, uint64_t epoch) {
    if (r && !r->drawing && r->damage_plan.active) r->damage_plan.backdrop_epoch = epoch;
}

int rune_gl_frame_damage_runs(RuneGL *r, const RuneGLDamageRun *runs, size_t count,
                              size_t instance_count) {
    if (!r || r->drawing || !r->damage_plan.active || r->damage_plan.count < 1 ||
        r->damage_plan.count > 8 || (!runs && count)) return 0;
    size_t end = 0;
    uint32_t rect = 0;
    for (size_t i = 0; i < count; ++i) {
        RuneGLDamageRun run = runs[i];
        if (run.rect >= (uint32_t)r->damage_plan.count || run.rect < rect ||
            (run.rect == rect && run.first < end) || run.first > instance_count ||
            !run.count || run.count > instance_count - run.first) return 0;
        rect = run.rect;
        end = (size_t)run.first + run.count;
    }
    r->damage_plan.run_clips = NULL;
    r->damage_plan.runs = runs;
    r->damage_plan.run_count = count;
    r->damage_plan.instance_count = instance_count;
    r->damage_plan.supplied_runs = 1;
    return 1;
}

void rune_gl_frame_damage_run_clips(RuneGL *r, const int32_t *clips, size_t count) {
    if (!r || r->drawing || !r->damage_plan.supplied_runs || count != r->damage_plan.run_count) return;
    r->damage_plan.run_clips = clips;
}

void rune_gl_end_damage_plan(RuneGL *r, int success) {
    if (!r || r->drawing) return;
    memset(&r->damage_plan, 0, sizeof r->damage_plan);
    if (!success) r->damage.valid = 0;
}

void rune_gl_release_damage_copy(RuneGL *r) {
    if (!r || r->drawing) return;
    rune_layers_release_damage_copy(r->layers);
    r->frames_since_partial = 0;
    rune_damage_release(&r->damage);
    r->last_damage = -1;
}

const int32_t *rune_gl_last_damage_rects(const RuneGL *r) { return r ? r->last_rects : NULL; }

int rune_gl_last_frame_damage(const RuneGL *r) { return r ? r->last_damage : -1; }

void rune_gl_frame_springs(RuneGL *r, uint32_t tracks, uint32_t ids, float seconds, float fraction) {
    if (r) r->springs = (RuneGLFrameSprings){ tracks, ids, seconds, fraction };
}

void rune_gl_frame_backdrops(RuneGL *r, const RuneGLBackdrop *records, size_t count) {
    if (r && r->layers && !r->drawing) rune_layers_backdrops(r->layers, records, count);
}

RuneGLBackdropStats rune_gl_backdrop_stats(const RuneGL *r) {
    return r && r->layers ? rune_layers_backdrop_stats(r->layers) : (RuneGLBackdropStats){0};
}

uint32_t rune_gl_element_program(RuneGL *r, const char *fragment, char *error, size_t capacity) {
    if (!r || r->drawing || !fragment) return 0;
    const char *vertex = "void main(){vec2 p = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2);"
                         "gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);}";
    GLuint program = rune_gl_program(&r->gl, r->es, vertex, fragment, error, capacity);
    if (program) {
        GLuint block = r->gl.GetUniformBlockIndex(program, "RuneShaderBlock");
        // A constant fragment may have optimized away the whole block.
        if (block != UINT32_MAX) r->gl.UniformBlockBinding(program, block, 0);
        r->gl.UseProgram(program);
        for (int i = 0; i < 4; ++i) {
            char name[] = "t_tex0";
            name[5] = (char)('0' + i);
            GLint location = r->gl.GetUniformLocation(program, name);
            if (location >= 0) r->gl.Uniform1i(location, i + 1);
        }
        r->gl.UseProgram(0);
    }
    return program;
}

void rune_gl_delete_element_program(RuneGL *r, uint32_t program) {
    if (r && program && !r->drawing) r->gl.DeleteProgram(program);
}

void rune_gl_frame_element_shaders(RuneGL *r, const uint32_t *records, size_t count) {
    if (r && r->layers && !r->drawing) rune_layers_element_shaders(r->layers, records, count, NULL, NULL);
}

void rune_gl_frame_filters(RuneGL *r, const uint32_t *records, size_t count) {
    if (r && r->layers) rune_layers_filters(r->layers, records, count);
}

void rune_gl_frame_fade_stops(RuneGL *r, float lo, float hi) {
    if (!r) return;
    if (memcmp(&r->fade_stops[0], &lo, sizeof(float)) != 0 ||
        memcmp(&r->fade_stops[1], &hi, sizeof(float)) != 0) {
        r->fade_stops[0] = lo;
        r->fade_stops[1] = hi;
        r->damage.valid = 0;
    }
    if (r->layers) rune_layers_fade_stops(r->layers, lo, hi);
}

void rune_gl_frame_subpixel_geom(RuneGL *r, const float geom[16]) {
    if (!r) return;
    static const float zero_geom[16] = {0};
    const float *src = geom ? geom : zero_geom;
    if (memcmp(r->subpixel_geom, src, sizeof(r->subpixel_geom)) != 0) {
        memcpy(r->subpixel_geom, src, sizeof(r->subpixel_geom));
        r->damage.valid = 0;
    }
}

#include "csd_corners.inc"

void rune_gl_destroy(RuneGL *r) {
    if (!r) return;
    free(r->pose.runs);
    rune_gl_cancel_subpixel(r);
    rune_damage_release(&r->damage);
    destroy_pinned(r);
    if (r->production) rune_production_destroy(r->production);
    rune_production_destroy(r->outline_program);
    rune_production_destroy(r->lcd_program);
    rune_production_destroy(r->mask_program);
    rune_production_destroy(r->unit_mask_program);
    rune_production_destroy(r->common_program);
    rune_production_destroy(r->atlas_program);
    r->atlas_program = NULL;
    r->atlas_failed = 0;
    if (r->atlas_buffer) r->gl.DeleteBuffers(1, &r->atlas_buffer);
    r->atlas_buffer = 0; r->atlas_buffer_bytes = 0;
    rune_production_destroy(r->cutout_program);
    r->cutout_program = NULL;
    r->cutout_failed = 0;
    rune_gl_cancel_compact(r);
    rune_compact_destroy(&r->gl, &r->compact);
    rune_production_destroy(r->lcd_atlas_program);
    r->lcd_atlas_program = NULL;
    r->lcd_atlas_draws = 0;
    if (r->corner_program) r->gl.DeleteProgram(r->corner_program);
    if (r->corner_vao) r->gl.DeleteVertexArrays(1, &r->corner_vao);
    if (r->corner_fbo) r->gl.DeleteFramebuffers(1, &r->corner_fbo);
    if (r->corner_texture) r->gl.DeleteTextures(1, &r->corner_texture);
    if (r->glyph_fill_target) r->gl.DeleteFramebuffers(1, &r->glyph_fill_target);
    if (r->glyph_fill_buffer) r->gl.DeleteBuffers(1, &r->glyph_fill_buffer);
    if (r->outline_texture) r->gl.DeleteTextures(1, &r->outline_texture);
    if (r->dummy_outline_texture) r->gl.DeleteTextures(1, &r->dummy_outline_texture);
    if (r->surfaces) rune_surfaces_destroy(r->surfaces);
    if (r->layers) rune_layers_destroy(r->layers);
    if (r->program) r->gl.DeleteProgram(r->program);
    if (r->vao) r->gl.DeleteVertexArrays(1, &r->vao);
    for (int i = 0; i < instance_ring_slots; ++i) {
        if (r->instance_buffers[i]) r->gl.DeleteBuffers(1, &r->instance_buffers[i]);
    }
    if (r->glyphs.texture) r->gl.DeleteTextures(1, &r->glyphs.texture);
    if (r->images.texture) r->gl.DeleteTextures(1, &r->images.texture);
    AtlasPages *tables[] = { &r->glyph_pages, &r->image_pages };
    for (size_t i = 0; i < 2; i++) {
        for (size_t page = 1; page < tables[i]->count; page++) {
            GLuint tex = tables[i]->extra[page - 1].texture;
            if (tex) r->gl.DeleteTextures(1, &tex);
        }
        free(tables[i]->extra);
    }
    if (r->empty_image) r->gl.DeleteTextures(1, &r->empty_image);
    free(r);
}

/* A lost context reclaims its objects. The same teardown still frees all
 * host-side caches; its delete dispatch must never address another context. */
static void RUNE_GL_CALL abandon_names(GLsizei count, const GLuint *names) {
    (void)count;
    (void)names;
}

static void RUNE_GL_CALL abandon_program(GLuint program) {
    (void)program;
}

void rune_gl_abandon(RuneGL *r) {
    if (!r) return;
    r->gl.DeleteProgram = abandon_program;
    r->gl.DeleteFramebuffers = abandon_names;
    r->gl.DeleteBuffers = abandon_names;
    r->gl.DeleteVertexArrays = abandon_names;
    r->gl.DeleteTextures = abandon_names;
    rune_gl_destroy(r);
}

void rune_gl_layer_cache_budget(RuneGL *r, uint64_t bytes) {
    rune_layers_cache_budget(r->layers, bytes);
}

/* Orphan the backing store, retaining the buffer name used by the VAO.
 * A replacement of the current slot invalidates its upload receipt and
 * every retained submission that can read it without a fresh write. */
static int resize_upload_slots(RuneGL *r, size_t demand, int trimming) {
    if (!r || r->drawing || r->pose.pending) return 0;
    int current_changed = 0;
    for (unsigned i = 0; i < instance_ring_slots; ++i) {
        size_t cap = r->instance_capacities[i];
        if (!cap) continue;
        size_t target = trimming
            ? rune_upload_trim(&r->instance_cooldown[i], cap, r->last_instance_bytes, 256 * 128)
            : rune_upload_demand(&r->instance_cooldown[i], cap, demand);
        if (!target) continue;
        r->gl.BindBuffer(GL_ARRAY_BUFFER, r->instance_buffers[i]);
        r->gl.BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)target, NULL, GL_STREAM_DRAW);
        r->instance_capacities[i] = target;
        if (i == r->instance_slot) current_changed = 1;
    }
    if (current_changed) {
        r->instance_slot_orphaned = 1;
        rune_gl_disarm_pose(r);
        r->damage.valid = 0;
        r->reuse_spring_instances = 0;
        r->spring_instance_count = 0;
        r->span_generation = 0;
        r->receipt.capacity = r->receipt.count = 0;
        if (++r->receipt.generation == 0) ++r->receipt.generation;
    }
    return current_changed;
}

int rune_gl_trim_upload_buffers(RuneGL *r) {
    if (!r || r->drawing) return 0;
    /* Glyph fills have already been submitted. Their instance contents
     * are never re-used, unlike the live main pass baseline. */
    size_t target = rune_upload_trim(&r->fill_cooldown, r->glyph_fill_capacity, 0, 64 * 128);
    if (target) {
        r->gl.BindBuffer(GL_ARRAY_BUFFER, r->glyph_fill_buffer);
        r->gl.BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)target, NULL, GL_STREAM_DRAW);
        r->glyph_fill_capacity = target;
    }
    return resize_upload_slots(r, 0, 1);
}

int rune_gl_prepare_instance_capacity(RuneGL *r, size_t count) {
    if (count > PTRDIFF_MAX / 128) return 0;
    return resize_upload_slots(r, count * 128, 0);
}

int rune_gl_damage_current(const RuneGL *r) {
    return r && r->damage.valid;
}

int rune_gl_trim_damage_active(RuneGL *r) {
    if (!r || r->drawing || r->frames_since_partial < 16) return 0;
    int allocated = rune_gl_resources(r).damage.bytes != 0;
    rune_gl_release_damage_copy(r);
    return allocated;
}

void rune_gl_integrated_spares(RuneGL *r, int integrated) {
    if (r && !r->drawing) rune_layers_integrated_spares(r->layers, integrated);
}

int rune_gl_trim_spares(RuneGL *r, int all) {
    return r && !r->drawing && rune_layers_trim_spares(r->layers, all);
}

void rune_gl_trim_unused(RuneGL *r) {
    if (!r || r->drawing) return;
    rune_layers_trim_unused(r->layers);
    (void)rune_gl_trim_damage_active(r);
}

void rune_gl_reset_drawn_frame_buffers(RuneGL *r) {
    if (!r || r->drawing) return;
    rune_gl_disarm_pose(r);
    rune_compact_free_buffers(&r->gl, &r->compact);
    r->spring_instance_count = 0;
    r->span_generation = 0;
    r->receipt.capacity = r->receipt.count = 0;
    r->receipt.generation++;
    memset(r->instance_cooldown, 0, sizeof(r->instance_cooldown));
    r->fill_cooldown = r->compact_cooldown = (RuneGLUploadCooldown){0};
    r->last_instance_bytes = 0;
    r->instance_slot_orphaned = 0;
    for (int i = 0; i < instance_ring_slots; ++i) {
        if (r->instance_buffers[i] && r->instance_capacities[i]) {
            r->gl.BindBuffer(GL_ARRAY_BUFFER, r->instance_buffers[i]);
            r->gl.BufferData(GL_ARRAY_BUFFER, 0, NULL, GL_STREAM_DRAW);
            r->instance_capacities[i] = 0;
        }
    }
    if (r->glyph_fill_buffer && r->glyph_fill_capacity) {
        r->gl.BindBuffer(GL_ARRAY_BUFFER, r->glyph_fill_buffer);
        r->gl.BufferData(GL_ARRAY_BUFFER, 0, NULL, GL_STREAM_DRAW);
        r->glyph_fill_capacity = 0;
    }
}

static void window_rest(RuneGL *r, int all, int keep_images) {
    rune_gl_release_damage_copy(r);
    rune_layers_window_rest(r->layers, all);
    if (all) {
        /* Primary image storage can be much larger than the window. Drop
         * its allocation along with secondary pages on a full rest. */
        if (!keep_images && r->images.texture) {
            r->gl.DeleteTextures(1, &r->images.texture);
            r->images = (Atlas){0};
            r->gl.ActiveTexture(GL_TEXTURE1);
            set_atlas_params(&r->gl, &r->images);
        }
        if (!keep_images) r->image_region_changed = 0;
        r->glyph_region_changed = 0;
        // The transparent image-page fallback is lazily recreated on
        // demand, like the atlas it belongs to.
        if (r->empty_image) {
            r->gl.DeleteTextures(1, &r->empty_image);
            r->empty_image = 0;
        }
        rune_gl_reset_drawn_frame_buffers(r);
        r->gl.Finish();
    }
}

void rune_gl_window_rest(RuneGL *r, int all) { window_rest(r, all, 0); }

void rune_gl_window_rest_keeping_images(RuneGL *r) { window_rest(r, 1, 1); }

void rune_gl_layer_cache_clear(RuneGL *r) {
    rune_layers_cache_clear(r->layers);
}

void rune_gl_layer_cache_remove(RuneGL *r, RuneGLCachedLayer layer) {
    if (r && !r->drawing) rune_layers_cache_remove(r->layers, layer);
}

RuneGLLayerStorage rune_gl_layer_storage(const RuneGL *r) {
    return r ? rune_layers_storage(r->layers) : (RuneGLLayerStorage){0};
}

RuneGLLayerCacheStats rune_gl_layer_cache_stats(RuneGL *r) {
    return rune_layers_cache_stats(r->layers);
}

int rune_gl_layer_cache_contains(RuneGL *r, RuneGLCachedLayer id) {
    return rune_layers_cache_contains(r->layers, id);
}

int rune_gl_prepare_layer_format(RuneGL *r, int srgb_blend, int match_surface) {
    if (!r || r->drawing || !r->layers) return 0;
    if (!rune_layers_prepare_format(r->layers, srgb_blend, match_surface)) return 0;
    rune_gl_release_damage_copy(r);
    return 1;
}

RuneGLLayerLimits rune_gl_layer_limits(const RuneGL *r) {
    return r && r->layers ? rune_layers_limits(r->layers) : (RuneGLLayerLimits){0};
}

size_t rune_gl_layer_textures(const RuneGL *r, RuneGLCachedTexture *out, size_t capacity) {
    return r && r->layers ? rune_layers_cache_textures(r->layers, out, capacity) : 0;
}

RuneGLDropShadowStats rune_gl_drop_shadow_stats(const RuneGL *r) {
    return rune_layers_drop_shadow_stats(r ? r->layers : NULL);
}

RuneGLLayerBlurStats rune_gl_layer_blur_stats(const RuneGL *r) {
    return rune_layers_blur_stats(r ? r->layers : NULL);
}

void rune_gl_frame_layer_plan(RuneGL *r, uint64_t generation) {
    if (r && !r->drawing) rune_layers_frame_plan(r->layers, generation);
}

uint64_t rune_gl_layer_plan_hits(const RuneGL *r) {
    return r ? rune_layers_plan_hits(r->layers) : 0;
}

void rune_gl_frame_layer_content(RuneGL *r, const uint64_t *pairs, size_t count) {
    if (r) rune_layers_content(r->layers, pairs, count);
}

void rune_gl_frame_tiles(RuneGL *r, const RuneGLTileJob *jobs, size_t count,
                         const RuneGLTileRun *runs, size_t run_count) {
    if (!r || r->drawing) return;
    r->tile_jobs = jobs;
    r->tile_job_count = jobs ? count : 0;
    r->tile_runs = runs;
    r->tile_run_count = runs ? run_count : 0;
}

size_t rune_gl_layer_cache_entries(RuneGL *r, RuneGLCachedLayer *out, size_t capacity) {
    return rune_layers_cache_entries(r->layers, out, capacity);
}

static void prepare_unpack(const RuneGLAPI *gl, int row_length) {
    gl->BindBuffer(GL_PIXEL_UNPACK_BUFFER, 0);
    gl->PixelStorei(GL_UNPACK_ALIGNMENT, 1);
    gl->PixelStorei(GL_UNPACK_ROW_LENGTH, row_length);
    gl->PixelStorei(GL_UNPACK_SKIP_PIXELS, 0);
    gl->PixelStorei(GL_UNPACK_SKIP_ROWS, 0);
}

/* Growth preserves the resident prefix on the GPU. Both attachments have
 * identical integer formats. A backend that refuses the blit can retry from
 * the CPU replay stream without losing the previous allocation. */
static int copy_outline_prefix(const RuneGLAPI *gl, GLuint source, GLuint target,
                               int rows, char *error, size_t size) {
    GLint read = 0, draw = 0, scissor = 0;
    gl->GetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &read);
    gl->GetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &draw);
    gl->GetIntegerv(GL_SCISSOR_TEST, &scissor);
    GLuint fbo[2] = {0};
    gl->GenFramebuffers(2, fbo);
    int complete = fbo[0] && fbo[1];
    if (complete) {
        gl->BindFramebuffer(GL_READ_FRAMEBUFFER, fbo[0]);
        gl->FramebufferTexture2D(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, source, 0);
        gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, fbo[1]);
        gl->FramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, target, 0);
        complete = gl->CheckFramebufferStatus(GL_READ_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE &&
                   gl->CheckFramebufferStatus(GL_DRAW_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
        if (complete) {
            if (scissor) gl->Disable(GL_SCISSOR_TEST);
            gl->BlitFramebuffer(0, 0, 1024, rows, 0, 0, 1024, rows, GL_COLOR_BUFFER_BIT, GL_NEAREST);
            if (scissor) gl->Enable(GL_SCISSOR_TEST);
        }
    }
    gl->BindFramebuffer(GL_READ_FRAMEBUFFER, (GLuint)read);
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)draw);
    gl->DeleteFramebuffers(2, fbo);
    if (!check_gl(gl, "Copying Rune outline records", error, size)) return 0;
    return complete || fail(error, size, "Rune outline copy attachments are incomplete");
}

int rune_gl_upload_outline_delta(RuneGL *r, int first, int end, const uint32_t *delta,
                                 char *error, size_t size) {
    if (!r || r->drawing || !delta || first < 0 || end <= first || end > 2048 * 1024 ||
        first > r->outline_rows * 1024 || (first != 0 && !r->outline_texture))
        return fail(error, size, "Invalid Rune outline delta");
    int rows = (end + 1023) / 1024;
    if (rows > r->max_texture_size || 1024 > r->max_texture_size)
        return fail(error, size, "Rune outline delta exceeds texture limits");

    const RuneGLAPI *gl = &r->gl;
    gl->ActiveTexture(GL_TEXTURE0 + 4);
    gl->BindSampler(4, 0);
    prepare_unpack(gl, 0);
    GLuint texture = r->outline_texture;
    int capacity = r->outline_rows;
    if (!texture || rows > capacity) {
        capacity = 1;
        while (capacity < rows) capacity *= 2;
        if (capacity > r->max_texture_size) capacity = rows;
        texture = 0;
        gl->GenTextures(1, &texture);
        gl->BindTexture(GL_TEXTURE_2D, texture);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        gl->TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA32UI, 1024, capacity, 0, GL_RGBA_INTEGER, GL_UNSIGNED_INT, NULL);
        if (!check_gl(gl, "Allocating Rune outline texture", error, size) ||
            (first && !copy_outline_prefix(gl, r->outline_texture, texture, (first + 1023) / 1024, error, size))) {
            if (texture) gl->DeleteTextures(1, &texture);
            return 0;
        }
    } else {
        gl->BindTexture(GL_TEXTURE_2D, texture);
    }

    /* A dirty interval has at most one leading fragment, a rectangle of
     * complete rows and one trailing fragment. The input is tightly packed. */
    for (int at = first; at < end; ) {
        int x = at % 1024;
        int width = end - at < 1024 - x ? end - at : 1024 - x;
        int height = width == 1024 ? (end - at) / 1024 : 1;
        gl->TexSubImage2D(GL_TEXTURE_2D, 0, x, at / 1024, width, height,
                          GL_RGBA_INTEGER, GL_UNSIGNED_INT, delta + (size_t)(at - first) * 4);
        at += width * height;
    }
    r->damage.valid = 0;
    if (!check_gl(gl, "Updating Rune outline delta", error, size)) {
        if (texture != r->outline_texture) gl->DeleteTextures(1, &texture);
        return 0;
    }
    if (texture != r->outline_texture) {
        if (r->outline_texture) gl->DeleteTextures(1, &r->outline_texture);
        r->outline_texture = texture;
        r->outline_rows = capacity;
    }
    return 1;
}

int rune_gl_upload_outline_rows(RuneGL *r, int rows, int first, const uint32_t *texels,
                                char *error, size_t size) {
    if (!r || r->drawing || !texels || rows < 1 || rows > 4096 || first < 0 || first >= rows ||
        rows > r->max_texture_size || 1024 > r->max_texture_size)
        return fail(error, size, "Invalid Rune outline storage dimensions");
    const RuneGLAPI *gl = &r->gl;
    gl->ActiveTexture(GL_TEXTURE0 + 4);
    gl->BindSampler(4, 0);
    if (!r->outline_texture) gl->GenTextures(1, &r->outline_texture);
    gl->BindTexture(GL_TEXTURE_2D, r->outline_texture);
    prepare_unpack(gl, 0);
    if (rows > r->outline_rows) {
        int capacity = 1;
        while (capacity < rows) capacity *= 2;
        if (capacity > r->max_texture_size) capacity = rows;
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        gl->TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA32UI, 1024, capacity, 0, GL_RGBA_INTEGER, GL_UNSIGNED_INT, NULL);
        if (!check_gl(gl, "Allocating Rune outline texture", error, size)) return 0;
        r->outline_rows = capacity;
        first = 0;
    }
    gl->TexSubImage2D(GL_TEXTURE_2D, 0, 0, first, 1024, rows - first, GL_RGBA_INTEGER, GL_UNSIGNED_INT,
                      texels + (size_t)first * 1024 * 4);
    r->damage.valid = 0;
    return check_gl(gl, "Updating Rune outline texture", error, size);
}

static int upload_region(RuneGL *r, const Atlas *atlas, int channels, int x0, int y0, int x1, int y1,
                         const uint8_t *next, char *error, size_t size) {
    if (channels == 4) r->image_region_changed = 1;
    else r->glyph_region_changed = 1;
    const RuneGLAPI *gl = &r->gl;
    gl->ActiveTexture(channels == 1 ? GL_TEXTURE0 : GL_TEXTURE1);
    gl->BindTexture(GL_TEXTURE_2D, atlas->texture);
    prepare_unpack(gl, atlas->width);
    size_t start = ((size_t)y0 * atlas->width + x0) * channels;
    gl->TexSubImage2D(GL_TEXTURE_2D, 0, x0, y0, x1 - x0, y1 - y0,
                      channels == 1 ? GL_RED : GL_RGBA, GL_UNSIGNED_BYTE, next + start);
    gl->PixelStorei(GL_UNPACK_ROW_LENGTH, 0);
    return check_gl(gl, "Updating Rune atlas region", error, size);
}

int rune_gl_read_glyph_page(RuneGL *r, RuneGLResolve resolve, size_t page, int32_t *width,
                            int32_t *height, uint8_t *bytes, size_t capacity) {
    if (!r || r->drawing || !resolve || !width || !height) return -1;
    if (page && page >= r->glyph_pages.count) return 0;
    const Atlas *atlas = page ? &r->glyph_pages.extra[page - 1] : &r->glyphs;
    if (!atlas->texture || atlas->width <= 0 || atlas->height <= 0) return 0;
    *width = atlas->width;
    *height = atlas->height;
    if (!bytes) return 1;
    const uint64_t texels = (uint64_t)atlas->width * atlas->height;
    if (texels > capacity || texels > SIZE_MAX / 4) return -1;

    /* ES guarantees RGBA/UNSIGNED_BYTE readback for a normalized color
     * attachment. The snapshot helper restores the PBO, read FBO and all
     * pack state. Undo its top-down flip to match glyph UV row zero. */
    uint8_t *rgba = malloc((size_t)texels * 4);
    if (!rgba) return -1;
    RuneGLAPI *gl = &r->gl;
    GLint previous = 0;
    GLuint fbo = 0;
    int ok = 0;
    gl->GetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &previous);
    gl->GenFramebuffers(1, &fbo);
    if (fbo) {
        gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, fbo);
        gl->FramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, atlas->texture, 0);
        if (gl->CheckFramebufferStatus(GL_DRAW_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE) {
            ok = rune_gl_window_snapshot(resolve, 0, 0, atlas->width, atlas->height, atlas->height,
                                         rgba, (size_t)texels * 4);
        }
        gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)previous);
        gl->DeleteFramebuffers(1, &fbo);
    }
    if (ok) {
        const size_t stride = (size_t)atlas->width;
        for (size_t y = 0; y < (size_t)atlas->height; ++y) {
            const uint8_t *row = rgba + ((size_t)atlas->height - 1 - y) * stride * 4;
            for (size_t x = 0; x < stride; ++x) bytes[y * stride + x] = row[x * 4];
        }
    }
    free(rgba);
    return ok ? 1 : -1;
}

int rune_gl_patch_atlas_region(RuneGL *r, int channels, size_t page, int width, int height,
                               int x0, int y0, int x1, int y1, const uint8_t *pixels, char *error, size_t size) {
    if (!r || r->drawing || !pixels || (channels != 1 && channels != 4))
        return fail(error, size, "Invalid Rune atlas page patch or renderer state");
    const AtlasPages *table = channels == 1 ? &r->glyph_pages : &r->image_pages;
    if (page && page >= table->count) return fail(error, size, "Atlas patch names a missing page");
    const Atlas *base = channels == 1 ? &r->glyphs : &r->images;
    const Atlas *atlas = page ? &table->extra[page - 1] : base;
    if (!atlas->texture || width != atlas->width || height != atlas->height ||
        x0 < 0 || y0 < 0 || x1 > width || y1 > height || x0 >= x1 || y0 >= y1)
        return fail(error, size, "Rune image patch is outside the resident page");
    return upload_region(r, atlas, channels, x0, y0, x1, y1, pixels, error, size);
}

static int patch_atlas(RuneGL *r, const Atlas *atlas, int channels, int width, int height,
                       const uint8_t *previous, const uint8_t *next, char *error, size_t size) {
    if (width <= 0 || height <= 0 || atlas->width != width || atlas->height != height) {
        return fail(error, size, "Rune atlas patch dimensions do not match the resident texture");
    }
    // Swift retains the old Array across frames. Equal addresses denote the
    // same immutable storage and require neither a comparison nor a driver call.
    if (previous == next) return 1;
    const size_t stride = (size_t)width * channels;
    if ((size_t)height > SIZE_MAX / stride) return fail(error, size, "Rune atlas byte count exceeds addressable memory");
    int x0 = width, x1 = 0, y0 = height, y1 = 0;
    for (int y = 0; y < height; ++y) {
        size_t row = (size_t)y * stride;
        const uint8_t *a = previous + row, *b = next + row;
        if (memcmp(a, b, stride) == 0) continue;
        if (y < y0) y0 = y;
        y1 = y + 1;
        int x = 0;
        while (x < x0 && memcmp(a + (size_t)x * channels, b + (size_t)x * channels, channels) == 0) ++x;
        x0 = x;
        x = width;
        while (x > x1) {
            size_t last = (size_t)(x - 1) * channels;
            if (memcmp(a + last, b + last, channels) != 0) break;
            --x;
        }
        x1 = x;
    }
    if (y1 == 0) return 1;
    return upload_region(r, atlas, channels, x0, y0, x1, y1, next, error, size);
}

int rune_gl_patch_atlas(RuneGL *r, int channels, int width, int height,
                        const uint8_t *previous, const uint8_t *next, char *error, size_t size) {
    if (!r || r->drawing || !previous || !next || (channels != 1 && channels != 4))
        return fail(error, size, "Invalid Rune atlas patch or renderer state");
    return patch_atlas(r, channels == 1 ? &r->glyphs : &r->images, channels, width, height, previous, next, error, size);
}

static int set_atlas(const RuneGLAPI *gl, Atlas *atlas, GLenum unit,
                     int width, int height, GLenum internal, GLenum format,
                     const uint8_t *data, char *error, size_t size) {
    int resize = width != atlas->width || height != atlas->height || internal != atlas->internal_format;
    if (!data) {
        if (resize) return fail(error, size, "New atlas dimensions or format require pixel data");
        return 1;
    }
    gl->ActiveTexture(unit);
    gl->BindTexture(GL_TEXTURE_2D, atlas->texture);
    if (resize) {
        gl->TexImage2D(GL_TEXTURE_2D, 0, (GLint)internal, width, height, 0, format, GL_UNSIGNED_BYTE, data);
    } else {
        gl->TexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, width, height, format, GL_UNSIGNED_BYTE, data);
    }
    if (!check_gl(gl, "Uploading Rune atlas", error, size)) return 0;
    atlas->width = width;
    atlas->height = height;
    atlas->internal_format = internal;
    return 1;
}

static int empty_texture(RuneGL *r, char *error, size_t size) {
    if (!r->empty_image) {
        Atlas blank = {0};
        uint8_t clear[4] = {0};
        prepare_unpack(&r->gl, 0);
        set_atlas_params(&r->gl, &blank);
        if (!set_atlas(&r->gl, &blank, GL_TEXTURE1, 1, 1, GL_SRGB8_ALPHA8, GL_RGBA, clear, error, size)) {
            r->gl.DeleteTextures(1, &blank.texture);
            return 0;
        }
        r->empty_image = blank.texture;
    }
    return 1;
}

int rune_gl_atlas_page_count(RuneGL *r, int channels, size_t count, char *error, size_t size) {
    if (!r || r->drawing || (channels != 1 && channels != 4) || count > (size_t)INT_MAX || count > SIZE_MAX / sizeof(Atlas))
        return fail(error, size, "Invalid Rune atlas page count or renderer state");
    AtlasPages *table = channels == 1 ? &r->glyph_pages : &r->image_pages;
    size_t old = table->count;
    if (old == count) return 1;
    if (count && channels == 4 && !empty_texture(r, error, size)) return 0;
    if (count > 1 && count > old) {
        Atlas *pages = realloc(table->extra, (count - 1) * sizeof(*pages));
        if (!pages) return fail(error, size, "Could not allocate Rune atlas page slots");
        size_t first = old > 1 ? old - 1 : 0;
        memset(pages + first, 0, (count - 1 - first) * sizeof(*pages));
        table->extra = pages;
    } else {
        for (size_t page = count > 1 ? count : 1; page < old; ++page) {
            if (table->extra[page - 1].texture) {
                if (channels == 1 && table->extra[page - 1].texture == r->glyph_fill_attached)
                    r->glyph_fill_attached = 0;
                r->gl.DeleteTextures(1, &table->extra[page - 1].texture);
            }
        }
        if (count <= 1) {
            free(table->extra);
            table->extra = NULL;
        }
    }
    r->damage.valid = 0;
    table->count = count;
    return 1;
}

int rune_gl_upload_atlas_page(RuneGL *r, int channels, size_t page, int width, int height, int srgb,
                              const uint8_t *previous, const uint8_t *pixels,
                              char *error, size_t size) {
    if (!r || r->drawing || (channels != 1 && channels != 4))
        return fail(error, size, "Invalid Rune atlas page slot or renderer state");
    AtlasPages *table = channels == 1 ? &r->glyph_pages : &r->image_pages;
    if (!page || page >= table->count) return fail(error, size, "Invalid Rune atlas page slot");
    Atlas *atlas = &table->extra[page - 1];
    if (!pixels) {
        if (atlas->texture) {
            if (channels == 1 && atlas->texture == r->glyph_fill_attached)
                r->glyph_fill_attached = 0;
            r->gl.DeleteTextures(1, &atlas->texture);
            *atlas = (Atlas){0};
            r->damage.valid = 0;
        }
        return 1;
    }
    if (width <= 0 || height <= 0 || width > r->max_texture_size || height > r->max_texture_size)
        return fail(error, size, "Rune atlas page exceeds texture limits");
    GLenum internal = channels == 1 ? GL_R8 : (srgb ? GL_SRGB8_ALPHA8 : GL_RGBA8);
    if (previous && atlas->width == width && atlas->height == height && atlas->internal_format == internal)
        return patch_atlas(r, atlas, channels, width, height, previous, pixels, error, size);
    if (!atlas->texture) set_atlas_params(&r->gl, atlas);
    r->damage.valid = 0;
    prepare_unpack(&r->gl, 0);
    return set_atlas(&r->gl, atlas, channels == 1 ? GL_TEXTURE0 : GL_TEXTURE1, width, height, internal,
                     channels == 1 ? GL_RED : GL_RGBA, pixels, error, size);
}

static int bind_glyph_target(RuneGL *r, Atlas *atlas, GLint *destination, char *error, size_t size) {
    const RuneGLAPI *gl = &r->gl;
    gl->GetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, destination);
    if (!r->glyph_fill_target) {
        gl->GenFramebuffers(1, &r->glyph_fill_target);
        r->glyph_fill_attached = 0;
    }
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, r->glyph_fill_target);
    if (r->glyph_fill_attached != atlas->texture) {
        gl->FramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, atlas->texture, 0);
        if (gl->CheckFramebufferStatus(GL_DRAW_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
            r->glyph_fill_attached = 0;
            gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)*destination);
            return fail(error, size, "The GPU cannot draw into Rune's R8 glyph atlas");
        }
        r->glyph_fill_attached = atlas->texture;
    }
    return 1;
}

#include "image_upload.inc"

int rune_gl_reset_glyph_page(RuneGL *r, size_t page, int width, int height, char *error, size_t size) {
    if (!r || r->drawing || (page && page >= r->glyph_pages.count) || width < 1 || height < 1 ||
        width > r->max_texture_size || height > r->max_texture_size)
        return fail(error, size, "Invalid Rune sparse glyph page");
    const RuneGLAPI *gl = &r->gl;
    Atlas *atlas = page ? &r->glyph_pages.extra[page - 1] : &r->glyphs;
    if (!atlas->texture) set_atlas_params(gl, atlas);
    if (atlas->width != width || atlas->height != height || atlas->internal_format != GL_R8) {
        prepare_unpack(gl, 0);
        gl->ActiveTexture(GL_TEXTURE0);
        gl->BindTexture(GL_TEXTURE_2D, atlas->texture);
        gl->TexImage2D(GL_TEXTURE_2D, 0, GL_R8, width, height, 0, GL_RED, GL_UNSIGNED_BYTE, NULL);
        if (!check_gl(gl, "Allocating Rune sparse glyph page", error, size)) return 0;
        atlas->width = width;
        atlas->height = height;
        atlas->internal_format = GL_R8;
        if (r->glyph_fill_attached == atlas->texture) r->glyph_fill_attached = 0;
    }

    /* Clear recycled slots on the GPU. A full CPU shadow is unnecessary. */
    GLint destination;
    if (!bind_glyph_target(r, atlas, &destination, error, size)) return 0;
    gl->Disable(GL_SCISSOR_TEST);
    gl->Disable(GL_RASTERIZER_DISCARD);
    gl->ColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
    gl->ClearColor(0, 0, 0, 0);
    gl->Clear(GL_COLOR_BUFFER_BIT);
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)destination);
    r->damage.valid = 0;
    return check_gl(gl, "Clearing Rune sparse glyph page", error, size);
}

int rune_gl_upload_glyph_slot(RuneGL *r, size_t page, int x, int y, int width, int height,
                              const uint8_t *data, char *error, size_t size) {
    if (!r || r->drawing || (page && page >= r->glyph_pages.count) || !data ||
        x < 0 || y < 0 || width < 1 || height < 1)
        return fail(error, size, "Invalid Rune glyph slot");
    const RuneGLAPI *gl = &r->gl;
    Atlas *atlas = page ? &r->glyph_pages.extra[page - 1] : &r->glyphs;
    if (!atlas->texture || atlas->internal_format != GL_R8 ||
        x > atlas->width - width || y > atlas->height - height)
        return fail(error, size, "Rune glyph slot outside the allocated page");
    prepare_unpack(gl, 0);
    gl->ActiveTexture(GL_TEXTURE0);
    gl->BindTexture(GL_TEXTURE_2D, atlas->texture);
    gl->TexSubImage2D(GL_TEXTURE_2D, 0, x, y, width, height, GL_RED, GL_UNSIGNED_BYTE, data);
    r->glyph_region_changed = 1;
    return check_gl(gl, "Writing Rune sparse glyph slot", error, size);
}

int rune_gl_fill_outline_masks(RuneGL *r, size_t page, int width, int height, const uint8_t *base,
                               const void *instances, size_t count, char *error, size_t size) {
    return rune_gl_fill_outline_masks_for_profile(r, page, width, height, base, instances, count, 0, error, size);
}

int rune_gl_fill_outline_masks_for_profile(RuneGL *r, size_t page, int width, int height, const uint8_t *base,
                                          const void *instances, size_t count, int unit_windfoil, char *error, size_t size) {
    if (!rune_gl_outline_eligible(r)) return fail(error, size, "Rune GPU glyph fills are unavailable");
    RuneGLProduction *program = unit_windfoil ? r->unit_mask_program : r->mask_program;
    if (!program) program = r->outline_program;
    if (!program || !r->outline_texture ||
        (page && page >= r->glyph_pages.count) || width < 1 || height < 1 ||
        width > r->max_texture_size || height > r->max_texture_size ||
        count > INT_MAX || count > PTRDIFF_MAX / 128 || (!instances && count))
        return fail(error, size, "Invalid Rune GPU glyph mask fill");
    const RuneGLAPI *gl = &r->gl;
    Atlas *atlas = page ? &r->glyph_pages.extra[page - 1] : &r->glyphs;
    // A deferred page can be created by its first fill before any CPU atlas upload.
    if (!atlas->texture) set_atlas_params(gl, atlas);
    prepare_unpack(gl, 0);
    int resized = width != atlas->width || height != atlas->height || GL_R8 != atlas->internal_format;
    if (!set_atlas(gl, atlas, GL_TEXTURE0, width, height, GL_R8, GL_RED, base, error, size)) return 0;
    if (resized && r->glyph_fill_attached == atlas->texture) r->glyph_fill_attached = 0;
    if (base || resized) r->damage.valid = 0;
    if (!count) return 1;
    if (!empty_texture(r, error, size)) return 0;
    GLint destination;
    if (!bind_glyph_target(r, atlas, &destination, error, size)) return 0;
    // Neither float sampler may refer to the R8 attachment, even when the shader
    // dynamically selects the integer outline store instead.
    for (GLuint unit = 0; unit < 2; ++unit) {
        gl->ActiveTexture(GL_TEXTURE0 + unit);
        gl->BindSampler(unit, 0);
        gl->BindTexture(GL_TEXTURE_2D, r->empty_image);
    }
    gl->ActiveTexture(GL_TEXTURE0 + 4);
    gl->BindSampler(4, 0);
    gl->BindTexture(GL_TEXTURE_2D, r->outline_texture);
    gl->Disable(GL_DEPTH_TEST);
    gl->Disable(GL_STENCIL_TEST);
    gl->Disable(GL_CULL_FACE);
    gl->Disable(GL_SCISSOR_TEST);
    gl->Disable(GL_RASTERIZER_DISCARD);
    gl->Disable(GL_BLEND);
    gl->ColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
    gl->Viewport(0, 0, width, height);
    if (!r->glyph_fill_buffer) gl->GenBuffers(1, &r->glyph_fill_buffer);
    gl->BindBuffer(GL_ARRAY_BUFFER, r->glyph_fill_buffer);
    size_t fill_bytes = count * 128;
    size_t shrunk = rune_upload_demand(&r->fill_cooldown, r->glyph_fill_capacity, fill_bytes);
    if (shrunk) {
        gl->BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)shrunk, NULL, GL_STREAM_DRAW);
        r->glyph_fill_capacity = shrunk;
    } else if (fill_bytes > r->glyph_fill_capacity) {
        size_t cap = rune_upload_instance_growth(r->glyph_fill_capacity, fill_bytes);
        gl->BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)cap, NULL, GL_STREAM_DRAW);
        r->glyph_fill_capacity = cap;
    }
    gl->BufferSubData(GL_ARRAY_BUFFER, 0, (GLsizeiptr)fill_bytes, instances);
    rune_production_batch(program, r->glyph_fill_buffer, width, height, 0, 0,
                          0, count, 0, 0, 1, 0, r->fade_stops, r->subpixel_geom, &r->springs, NULL);
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)destination);
    r->glyph_region_changed = 1;
    return check_gl(gl, "Filling Rune GPU glyph masks", error, size);
}

/* Select once per existing texture-page batch. Mixed batches stay on the
 * general program so alternating borders and labels don't split painter order
 * into an extra GL draw for every primitive. */
static int common_frame_batch(const void *instances, size_t first, size_t count) {
    const uint8_t *bytes = (const uint8_t *)instances + first * 128;
    for (size_t i = 0; i < count; ++i, bytes += 128) {
        const float *p = (const float *)bytes;
        if (p[16] != 0) return 0;
        if (p[17] == 0) {
            if (p[4] < 0 || p[5] < 0 || p[6] < 0 || p[7] < 0 || (p[22] == 0 && p[23] < 0)) return 0;
        } else if (p[17] == 2) {
            if (p[4] != 0 || p[7] != 0 || p[22] != 0) return 0;
        } else return 0;
        uint32_t fade[4];
        memcpy(fade, bytes + 112, sizeof(fade));
        if (fade[0] || fade[1] || fade[3]) return 0;
    }
    return 1;
}

static GLuint ensure_dummy_outline_texture(RuneGL *r) {
    if (r->dummy_outline_texture) return r->dummy_outline_texture;
    const RuneGLAPI *gl = &r->gl;
    gl->ActiveTexture(GL_TEXTURE0 + 4);
    gl->BindSampler(4, 0);
    gl->GenTextures(1, &r->dummy_outline_texture);
    gl->BindTexture(GL_TEXTURE_2D, r->dummy_outline_texture);
    prepare_unpack(gl, 0);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    const uint32_t zero[4] = { 0, 0, 0, 0 };
    gl->TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA32UI, 1, 1, 0, GL_RGBA_INTEGER, GL_UNSIGNED_INT, zero);
    return r->dummy_outline_texture;
}

static int batch_has_lcd_glyph(const void *instances, size_t first, size_t count) {
    const uint8_t *bytes = (const uint8_t *)instances + first * 128;
    for (size_t i = 0; i < count; ++i, bytes += 128) {
        const float *p = (const float *)bytes;
        if (p[17] == 2.0f && !(p[7] > 0.0f) && p[4] > 0.5f && !(p[22] > 0.0f) && p[16] == 0.0f) {
            return 1;
        }
        if (p[17] == 2.0f && p[7] > 0.0f &&
            ((p[15] >= 1.5f && p[15] < 2.5f) || (p[19] >= 0 && p[15] >= 3.5f && p[15] < 4.5f))) {
            return 1;
        }
    }
    return 0;
}

// The no-outline variant is valid only if every visible instance is
// bitmap LCD. Mixed batches and retained runs without a shadow keep
// their full dual-source shader, even when the first glyph is bitmap.
static int only_atlas_lcd(const void *instances, size_t start, size_t count) {
    if (!instances || !count) return 0;
    const float *p = (const float *)instances + start * 32;
    for (size_t i = 0; i < count; ++i, p += 32) {
        if (p[17] != 2.0f || p[7] > 0 || !(p[4] > 0.5f) || p[22] > 0 || p[16] != 0) return 0;
    }
    return 1;
}

void rune_gl_disarm_pose(RuneGL *r) {
    if (!r || r->drawing) return;
    rune_layers_pose_release(r->layers);
    free(r->pose.runs);
    r->pose = (RuneGLPose){0};
}

int rune_gl_prepare_pose(RuneGL *r, uint32_t prefix_end, uint32_t retained_end, uint32_t count) {
    if (!r || r->drawing || !rune_production_supports_pose(r->production) ||
        r->springs.tracks || r->springs.ids || count > INT_MAX ||
        prefix_end > retained_end || retained_end > count) return 0;
    rune_layers_pose_release(r->layers);
    r->pose.stationary_count = 0;
    r->pose.generation = 0;
    r->pose.pending = 1;
    r->pose.prefix_end = prefix_end;
    r->pose.retained_end = retained_end;
    r->pose.total = count;
    return 1;
}

int rune_gl_pose_armed(const RuneGL *r, int width, int height, int srgb_blend) {
    return r && !r->drawing && !r->pose.pending && !r->springs.tracks && !r->springs.ids &&
           r->pose.generation && r->pose.generation == r->receipt.generation &&
           rune_layers_pose_ready(r->layers, r->pose.stationary_count) &&
           width == r->pose.width && height == r->pose.height && srgb_blend == r->pose.srgb;
}

/* Freeze the page bindings and LCD variant at arm time. No instance walk or
 * atlas lookups are necessary when only the retained projection changes. */
static void collect_pose_run(RuneGL *r, const void *instances, GLuint glyph, RuneGLImageView image,
                             size_t start, size_t count) {
    RuneGLPose *p = &r->pose;
    if (p->refused) return;
    if (p->used == p->capacity) {
        size_t cap = p->capacity ? p->capacity * 2 : 8;
        if (cap < p->capacity || cap > SIZE_MAX / sizeof(*p->runs)) { p->refused = 1; return; }
        RuneGLPoseRun *runs = realloc(p->runs, cap * sizeof(*p->runs));
        if (!runs) { p->refused = 1; return; }
        p->capacity = cap;
        p->runs = runs;
    }
    int lcd = (r->outline_program || r->lcd_program) && batch_has_lcd_glyph(instances, start, count);
    p->runs[p->used++] = (RuneGLPoseRun){start, count, glyph, image, lcd, 0};
}

static void draw_pipeline(RuneGL *r, const void *instances, GLuint glyph_texture, RuneGLImageView image_texture,
                          int production, int width, int height, int srgb_blend,
                          int in_layer, size_t start, size_t count, unsigned slot) {
    if (!count) return;
    if (r->pose.collecting) {
        collect_pose_run(r, instances, glyph_texture, image_texture, start, count);
        return;
    }
    const RuneGLAPI *gl = &r->gl;
    gl->ActiveTexture(GL_TEXTURE0);
    gl->BindTexture(GL_TEXTURE_2D, glyph_texture);
    gl->ActiveTexture(GL_TEXTURE1);
    gl->BindTexture(GL_TEXTURE_2D, image_texture.texture);
    gl->Enable(GL_BLEND);
    gl->BlendEquation(GL_FUNC_ADD);
    gl->BlendFunc(GL_ONE, (production && rune_layers_additive(r->layers)) ? GL_ONE : GL_ONE_MINUS_SRC_ALPHA);
    if (production) {
        int x, y;
        rune_layers_target_geometry(r->layers, &x, &y, &width, &height);
        gl->Viewport(0, 0, width, height);
        RuneGLProduction *program = r->production;
        // A retained pose can translate by fractional pixels. Reverting to
        // the blended shader preserves antialiased edges on those frames,
        // caller-scaled targets and projections that shrink the viewport.
        const float *project = r->pose.projection;
        if (slot == pin_rect_opaque && (rune_layers_additive(r->layers) || r->capture_load || (project &&
            (project[2] != 0 || project[3] != 0 ||
             project[0] != truncf(project[0]) || project[1] != truncf(project[1]))))) {
            slot = r->pinned[pin_rect_fast] ? pin_rect_fast : r->pinned[0] ? 0 : draw_general;
        }
        if (slot == draw_cutout && r->cutout_program) {
            program = r->cutout_program;
        } else if (slot < pin_count && r->pinned[slot]) {
            program = r->pinned[slot];
            r->pinned_draws[slot]++;
            if (slot == pin_rect_opaque) gl->Disable(GL_BLEND);
            if (slot == 2) {
                GLuint outline_tex = r->outline_texture ? r->outline_texture : ensure_dummy_outline_texture(r);
                gl->ActiveTexture(GL_TEXTURE0 + 4);
                gl->BindSampler(4, 0);
                gl->BindTexture(GL_TEXTURE_2D, outline_tex);
                gl->ActiveTexture(GL_TEXTURE1);
            }
        } else if (instances && r->common_program && !r->springs.tracks && common_frame_batch(instances, start, count)) {
            program = r->common_program;
        } else if (!r->springs.tracks && (r->use_outlines || ((r->outline_program || r->lcd_program) && (instances ? batch_has_lcd_glyph(instances, start, count) : r->pose.lcd)))) {
            int batch_lcd = !r->use_outlines;
            int want_lcd = (r->use_lcd || batch_lcd) && r->lcd_program != NULL;
            int dual = want_lcd && r->opaque_root && !in_layer && !rune_layers_additive(r->layers);
            program = dual ? r->lcd_program : (r->outline_program ? r->outline_program : r->production);
            if (dual) {
                gl->BlendFunc(GL_ONE, GL_ONE_MINUS_SRC1_COLOR);
                if (r->lcd_atlas_enabled && r->lcd_atlas_program && only_atlas_lcd(instances, start, count)) {
                    program = r->lcd_atlas_program;
                    r->lcd_atlas_draws++;
                }
            }
            if (program == r->lcd_program || program == r->outline_program) {
                GLuint outline_tex = r->outline_texture ? r->outline_texture : ensure_dummy_outline_texture(r);
                gl->ActiveTexture(GL_TEXTURE0 + 4);
                gl->BindSampler(4, 0);
                gl->BindTexture(GL_TEXTURE_2D, outline_tex);
                gl->ActiveTexture(GL_TEXTURE1);
            }
        }
        if (r->glyph_observer && instances) {
            uint32_t flags = (in_layer ? 2u : 0u) | ((program == r->lcd_program || program == r->lcd_atlas_program) ? 4u : 0u)
                           | (r->springs.tracks ? 8u : 0u)
                           | ((slot < pin_count && program == r->pinned[slot]) || program == r->lcd_atlas_program ? 16u : 0u);
            r->glyph_observer(r->glyph_user, start, count, flags);
        }
        // uInLayer bypasses the window UNorm clamp. The same is required for
        // direct EDR draws into a floating capture root, including text.
        const int floating = in_layer || rune_layers_floating_root(r->layers);
        rune_production_batch(program, r->instance_buffers[r->instance_slot], width, height, x, y, start, count,
                              srgb_blend, floating, 0, image_texture.linear, r->fade_stops, r->subpixel_geom, &r->springs, r->pose.projection);
        return;
    }
    gl->UseProgram(r->program);
    gl->Uniform2f(r->viewport_uniform, (float)width, (float)height);
    gl->Uniform1i(r->reference_image_encoded, srgb_blend);
    gl->BindVertexArray(r->vao);
    gl->BindBuffer(GL_ARRAY_BUFFER, r->instance_buffers[r->instance_slot]);
    for (GLuint slot = 0; slot < primitive_slots; slot++) {
        uintptr_t offset = start * PRIMITIVE_BYTES + slot * 4 * sizeof(float);
        gl->VertexAttribPointer(slot, 4, GL_FLOAT, GL_FALSE, PRIMITIVE_BYTES, (const void *)offset);
    }
    rune_gl_note_draw(gl);
    gl->DrawArraysInstanced(GL_TRIANGLE_STRIP, 0, 4, (GLsizei)count);
}

// Image page changes, damage, compact glyphs and occlusion can each cut a
// run. Intersect the table with the surviving wide range in painter order.
static void draw_wide_batch(RuneGL *r, const void *instances, GLuint glyph, RuneGLImageView image,
                            int production, int width, int height, int srgb,
                            int layer, size_t first, size_t count) {
    if (!count) return;
    if (!production || layer || !instances || !r->pinned_active || first >= r->pinned_length ||
        count > r->pinned_length - first) {
        draw_pipeline(r, instances, glyph, image, production, width, height, srgb, layer, first, count, draw_general);
        return;
    }
    size_t index = 0, upper = r->pinned_count, end = first + count;
    while (index < upper) {
        size_t mid = index + (upper - index) / 2;
        if (r->pinned_runs[mid*4 + 1] <= first) index = mid + 1;
        else upper = mid;
    }
    while (first < end && index < r->pinned_count) {
        const uint32_t *run = r->pinned_runs + 4*index++;
        if (run[0] >= end) break;
        if (first < run[0]) {
            draw_pipeline(r, instances, glyph, image, 1, width, height, srgb, 0, first, run[0] - first, draw_general);
            first = run[0];
        }
        size_t stop = run[1] < end ? run[1] : end;
        draw_pipeline(r, instances, glyph, image, 1, width, height, srgb, 0, first, stop - first, run[2]);
        first = stop;
    }
    if (first < end)
        draw_pipeline(r, instances, glyph, image, 1, width, height, srgb, 0, first, end - first, draw_general);
}

/* Intersect compact runs with this already-visible page batch. A damage
 * rectangle may begin in the middle of a run, so the compact vertex offset
 * is relative to the original wide slot rather than the clipped draw. */
static void draw_bound_batch(RuneGL *r, const void *instances, GLuint glyph, RuneGLImageView image,
                             int production, int width, int height, int srgb, int layer,
                             size_t start, size_t count) {
    const RuneGLCompact *c = &r->compact;
    const RuneGLCompactRun *runs = c->input.runs;
    size_t end = start + count;
    if (production && instances && c->input.run_count) {
        const RuneGLAPI *gl = &r->gl;
        for (size_t i = rune_compact_first(c, start); i < c->input.run_count && runs[i].first < end; ++i) {
            const RuneGLCompactRun *run = &runs[i];
            if (run->first > start) {
                draw_wide_batch(r, instances, glyph, image, production, width, height, srgb, layer,
                                start, run->first - start);
                start = run->first;
            }
            size_t limit = run->end < end ? run->end : end;
            int x, y, w = width, h = height;
            rune_layers_target_geometry(r->layers, &x, &y, &w, &h);
            gl->Viewport(0, 0, w, h);
            gl->ActiveTexture(GL_TEXTURE0);
            gl->BindTexture(GL_TEXTURE_2D, glyph);
            gl->Enable(GL_BLEND);
            gl->BlendEquation(GL_FUNC_ADD);
            int dual = (run->block & RUNE_COMPACT_LCD) != 0;
            gl->BlendFunc(GL_ONE, dual ? GL_ONE_MINUS_SRC1_COLOR : GL_ONE_MINUS_SRC_ALPHA);
            if (r->glyph_observer)
                r->glyph_observer(r->glyph_user, start, limit - start, 1u | (layer ? 2u : 0u) | (dual ? 4u : 0u));
            rune_compact_draw(gl, c, run, start, limit, w, h, x, y, srgb,
                              layer || rune_layers_floating_root(r->layers), r->fade_stops);
            start = limit;
        }
    }
    if (start < end)
        draw_wide_batch(r, instances, glyph, image, production, width, height, srgb, layer, start, end - start);
}

int rune_gl_instance_batches(RuneGL *r, const uint32_t *ranges, size_t count, size_t wide_count) {
    if (!r || r->drawing) return 0;
    r->page_batches_active = 0;
    r->page_batches = NULL;
    r->page_batch_count = 0;
    r->page_batch_length = 0;
    if (!count) return 1;
    if (!ranges || count > wide_count || wide_count > UINT32_MAX || count > SIZE_MAX / (4 * sizeof(uint32_t)))
        return 0;
    size_t previous = 0;
    for (size_t i = 0; i < count; ++i) {
        const uint32_t *entry = ranges + 4 * i;
        if (entry[0] != previous || entry[1] <= previous || entry[1] > wide_count) return 0;
        previous = entry[1];
    }
    if (previous != wide_count) return 0;
    r->page_batches = ranges;
    r->page_batch_count = count;
    r->page_batch_length = wide_count;
    return 1;
}

static GLuint page_texture(const AtlasPages *pages, uint32_t index, GLuint base, GLuint missing) {
    if (!index || !pages->count) return base;
    if (index >= pages->count || !pages->extra[index - 1].texture) return missing;
    return pages->extra[index - 1].texture;
}

static RuneGLImageView image_view(const RuneGL *r, int production, size_t page, GLuint fallback) {
    if (production && page < r->image_view_count && r->image_views[page].texture)
        return r->image_views[page];
    if (production && r->plain_image_pages) {
        const Atlas *slot = page && page < r->image_pages.count ? &r->image_pages.extra[page - 1] : &r->images;
        if (slot->texture == fallback && slot->internal_format == GL_RGBA8)
            return (RuneGLImageView){fallback, 2};
    }
    return (RuneGLImageView){fallback, 0};
}

// Resolve after this frame's page uploads. Direct compressed handles take
// precedence over the dense atlas view, exactly as for ordinary images.
static int shader_image(const void *context, uint32_t page, GLuint *texture, uint32_t *flags) {
    const RuneGL *r = context;
    GLuint base = page && !r->image_pages.count ? 0 :
        page_texture(&r->image_pages, page, r->images.texture, 0);
    RuneGLImageView view = page != UINT32_MAX ? image_view(r, 1, page, base) : (RuneGLImageView){0};
    *texture = view.texture ? view.texture : r->empty_image;
    if (!view.texture || view.texture == r->empty_image) return 0;
    // Match image_texel in frame.frag. A mixed RGBA8 page needs manual
    // decoding for sRGB data, an sRGB view needs the inverse for linear data.
    // Bit 256 is local to this binding, never stored in the image atlas.
    if ((*flags & 16u) ? view.linear == 0 : view.linear == 2) *flags |= 256u;
    return 1;
}

void rune_gl_frame_element_textures(RuneGL *r, const uint32_t *records, size_t count) {
    if (!r || !r->layers || r->drawing) return;
    if (records && count) (void)empty_texture(r, NULL, 0);
    rune_layers_element_shaders(r->layers, records, count, r, shader_image);
}

/* Glyphs and images use page-local texels and independent bindings. Keep intervening
 * primitives in their original painter order until one of the bindings changes. */
static void draw_visible_batch(RuneGL *r, const void *instances, int production, int width, int height, int srgb_blend,
                       int in_layer, size_t start, size_t count) {
    if (!count) return;
    GLuint glyph = r->glyphs.texture;
    RuneGLImageView image = image_view(r, production, 0, r->images.texture);
    size_t first = start, end = start + count;
    if (r->page_batches_active && end <= r->page_batch_length) {
        size_t lo = 0, hi = r->page_batch_count;
        while (lo < hi) {
            size_t mid = lo + (hi - lo) / 2;
            if (r->page_batches[4 * mid + 1] <= start) lo = mid + 1;
            else hi = mid;
        }
        while (first < end && lo < r->page_batch_count) {
            const uint32_t *entry = r->page_batches + 4 * lo++;
            size_t stop = entry[1] < end ? entry[1] : end;
            GLuint g = entry[2] && entry[2] >= r->glyph_pages.count ? 0
                : page_texture(&r->glyph_pages, entry[2], glyph, 0);
            if (!g && entry[2]) {
                /* A solid run can inherit a released glyph page. It
                 * may use the base binding. Actual glyphs must never do so. */
                int has_glyph = !instances;
                for (size_t i = first; !has_glyph && i < stop; ++i) {
                    const float *entry_instance = (const float *)((const uint8_t *)instances + i * 128);
                    has_glyph = entry_instance[17] == 2;
                }
                if (has_glyph) { first = stop; continue; }
                g = glyph;
            }
            RuneGLImageView img = image_view(r, production, entry[3],
                page_texture(&r->image_pages, entry[3], image.texture, r->empty_image));
            draw_bound_batch(r, instances, g, img, production, width, height, srgb_blend, in_layer, first, stop - first);
            first = stop;
        }
        return;
    }
    if (r->image_pages.count || r->glyph_pages.count || r->image_view_count) {
        const size_t stride = production ? 128 : PRIMITIVE_BYTES;
        for (size_t i = start; i < end; ++i) {
            const float *instance = (const float *)((const uint8_t *)instances + i * stride);
            const int is_glyph = instance[17] == 2;
            if (!is_glyph && instance[17] != 7) continue;
            const AtlasPages *table = is_glyph ? &r->glyph_pages : &r->image_pages;
            if (!table->count && (is_glyph || !r->image_view_count)) continue;
            float page = instance[is_glyph && production ? 18 : 16];
            if (is_glyph && page >= 1.0f &&
                ((double)page >= (double)table->count || !table->extra[(size_t)page - 1].texture)) {
                if (i > first)
                    draw_bound_batch(r, instances, glyph, image, production, width, height, srgb_blend, in_layer, first, i - first);
                first = i + 1;
                continue;
            }
            GLuint base = is_glyph ? r->glyphs.texture : r->images.texture;
            GLuint wanted = is_glyph || page < 1.0f ? base : r->empty_image;
            if (page >= 1.0f && (double)page < (double)table->count) {
                GLuint resident = table->extra[(size_t)page - 1].texture;
                if (resident) wanted = resident;
            }
            size_t index = (page >= 1 && (double)page < (double)r->image_view_count) ? (size_t)page :
                           (page < 1 ? 0 : SIZE_MAX);
            RuneGLImageView next = is_glyph ? image : image_view(r, production, index, wanted);
            if (is_glyph ? glyph == wanted : (image.texture == next.texture && image.linear == next.linear)) continue;
            if (i != first)
                draw_bound_batch(r, instances, glyph, image, production, width, height, srgb_blend, in_layer, first, i - first);
            first = i;
            if (is_glyph) glyph = wanted; else image = next;
        }
    }
    draw_bound_batch(r, instances, glyph, image, production, width, height, srgb_blend, in_layer, first, end - first);
}

#include "blur_atlas.inc"

void rune_gl_frame_ground(RuneGL *r, int cleared) {
    if (r && !r->drawing) r->ground_cleared = cleared;
}

void rune_gl_instance_occlusion(RuneGL *r, const uint32_t *covered_by, size_t count) {
    if (!r || r->drawing) return;
    r->covered_by = covered_by;
    r->cover_count = count;
}

static void draw_batch(RuneGL *r, const void *instances, int production, int width, int height, int srgb_blend,
                       int in_layer, size_t start, size_t count) {
    if (!count) return;
    if (!r->cover_active || start > r->cover_count || count > r->cover_count - start) {
        draw_visible_batch(r, instances, production, width, height, srgb_blend, in_layer, start, count);
        return;
    }
    size_t end = start + count, i = start;
    while (i < end) {
        while (i < end && r->covered_by[i] > i && r->covered_by[i] < r->cover_count) ++i;
        size_t first = i;
        while (i < end && (r->covered_by[i] <= i || r->covered_by[i] >= r->cover_count)) ++i;
        if (i > first)
            draw_visible_batch(r, instances, production, width, height, srgb_blend, in_layer, first, i - first);
    }
}

/* A hidden or cached group skips all children, including its native surfaces. */
static size_t matching_layer_end(const void *instances, size_t begin, size_t count) {
    int depth = 1;
    for (size_t i = begin + 1; i < count; ++i) {
        const float *instance = (const float *)((const uint8_t *)instances + i * 128);
        if (instance[17] == 8) ++depth;
        if (instance[17] == 9 && --depth == 0) return i;
    }
    return count;
}

/* Validate every range before borrowing the tile target. In particular,
 * ranges may not escape into the parent, even if a client supplied a
 * malformed job table. The normal draw batches keep atlas and compact
 * glyph bindings indexed by the original, absolute stream positions. */
static int draw_tiles(RuneGL *r, const void *instances, const void *marker, const void *instance,
                      size_t *cursor, size_t first, size_t end, int width, int height,
                      int srgb, char *error, size_t size) {
    const RuneGLAPI *gl = &r->gl;
    while (*cursor < r->tile_job_count && r->tile_jobs[*cursor].marker == first) {
        const RuneGLTileJob *job = &r->tile_jobs[(*cursor)++];
        if (job->end != end || job->first_run > r->tile_run_count ||
            job->run_count > r->tile_run_count - job->first_run)
            return fail(error, size, "Invalid Rune tile draw table");
        for (size_t j = 0; j < job->run_count; ++j) {
            RuneGLTileRun run = r->tile_runs[job->first_run + j];
            if (run.first <= first || run.first >= end || run.count > end - run.first ||
                run.left > job->texture.width || run.width > job->texture.width - run.left ||
                run.top > job->texture.height || run.height > job->texture.height - run.top)
                return fail(error, size, "Invalid Rune tile draw range");
        }
        int result = rune_layers_begin_tile(r->layers, job, marker, instance, error, size);
        if (!result) return 0;
        if (result == 1) continue;
        int tile_h = (int)((job->texture.height + 63u) & ~63u);
        gl->Enable(GL_SCISSOR_TEST);
        for (size_t j = 0; j < job->run_count; ++j) {
            RuneGLTileRun run = r->tile_runs[job->first_run + j];
            gl->Scissor((int)run.left, tile_h - (int)run.top - (int)run.height, (int)run.width, (int)run.height);
            draw_batch(r, instances, 1, width, height, srgb, 1, run.first, run.count);
        }
        gl->Disable(GL_SCISSOR_TEST);
        rune_layers_end_tile(r->layers, job, marker, instance);
    }
    return 1;
}

void rune_gl_reuse_spring_instances(RuneGL *r, int same_storage) {
    if (r) r->reuse_spring_instances = same_storage;
}

int rune_gl_image_promotions(RuneGL *r, const uint32_t *triples, size_t span_count,
                             const void *replacements, size_t replacement_count, size_t wide_count) {
    if (!r || r->drawing) return 0;
    r->image_span_count = 0;
    r->image_spans = NULL;
    r->image_replacements = NULL;
    if (!span_count) return 1;
    if (!triples || !replacements || wide_count > PTRDIFF_MAX / 128 ||
        span_count > replacement_count || replacement_count > wide_count) return 0;
    size_t end = 0;
    for (size_t i = 0; i < span_count; ++i) {
        size_t first = triples[3*i], length = triples[3*i+1], source = triples[3*i+2];
        if (!length || first < end || first > wide_count || length > wide_count - first ||
            source > replacement_count || length > replacement_count - source) return 0;
        end = first + length;
    }
    r->image_span_count = span_count;
    r->image_spans = triples;
    r->image_replacements = replacements;
    r->image_wide_count = wide_count;
    return 1;
}

static void write_wide_instances(RuneGL *r, const void *instances, size_t first, size_t count) {
    const RuneGLAPI *gl = &r->gl;
    const uint32_t *spans = r->image_spans;
    size_t end = first + count;
    size_t lo = 0, hi = r->image_span_count;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        if ((size_t)spans[3*mid] + spans[3*mid+1] <= first) lo = mid + 1;
        else hi = mid;
    }
    for (size_t i = lo; i < r->image_span_count && spans[3*i] < end; ++i) {
        size_t start = spans[3*i], limit = start + spans[3*i+1];
        if (start > first) {
            rune_compact_write_wide(gl, &r->compact, instances, first, start - first);
            first = start;
        }
        if (limit > end) limit = end;
        size_t source = spans[3*i+2] + first - start;
        gl->BufferSubData(GL_ARRAY_BUFFER, first * 128, (limit - first) * 128, r->image_replacements + source * 128);
        first = limit;
    }
    if (first < end) rune_compact_write_wide(gl, &r->compact, instances, first, end - first);
}

int rune_gl_compile_lcd_atlas(RuneGL *r, const char *vertex, const char *fragment,
                              int wait, char *error, size_t size) {
    if (!r || r->drawing) return fail(error, size, "Invalid Rune LCD atlas pipeline");
    if (r->lcd_atlas_program) return 1;
    GLuint program = 0;
    int status = poll_shader_link(r, &r->compact_build[2], RUNE_GL_LCD_ATLAS,
                                  vertex, fragment, wait, &program, error, size);
    if (status != 1) return status;
    r->lcd_atlas_program = rune_production_adopt(&r->gl, program, RUNE_GL_LCD_ATLAS, error, size);
    return r->lcd_atlas_program != NULL;
}

void rune_gl_enable_lcd_atlas(RuneGL *r, int enabled) {
    if (r && !r->drawing) r->lcd_atlas_enabled = enabled;
}

uint64_t rune_gl_lcd_atlas_draws(const RuneGL *r) {
    return r ? r->lcd_atlas_draws : 0;
}

int rune_gl_compile_compact(RuneGL *r, int lcd, const char *vertex, const char *fragment,
                            int wait, char *error, size_t size) {
    if (!r || r->drawing) return fail(error, size, "Invalid Rune compact pipeline");
    if (lcd ? r->compact.lcd.program : r->compact.gray.program) return 1;
    GLuint program = 0;
    int status = poll_shader_link(r, &r->compact_build[lcd != 0], lcd ? RUNE_GL_OUTLINE_LCD : RUNE_GL_FRAME,
                                  vertex, fragment, wait, &program, error, size);
    if (status != 1) return status;
    return rune_compact_adopt(&r->gl, &r->compact, lcd, program, error, size);
}

int rune_gl_prepare_compact(RuneGL *r, const char *vertex, const char *fragment,
                            char *error, size_t capacity) {
    return rune_gl_compile_compact(r, 0, vertex, fragment, 1, error, capacity);
}

int rune_gl_prepare_compact_lcd(RuneGL *r, const char *vertex, const char *fragment,
                                char *error, size_t capacity) {
    return rune_gl_compile_compact(r, 1, vertex, fragment, 1, error, capacity);
}

int rune_gl_compact_allowed(const RuneGL *r) {
    return r && !r->drawing && !r->springs.ids && !r->springs.tracks && !r->pose.pending;
}

int rune_gl_compact_needs_full(const RuneGL *r, size_t glyphs, size_t styles) {
    return !r || glyphs > r->compact.vertex_capacity || styles > r->compact.style_capacity;
}

int rune_gl_compact_glyphs(RuneGL *r, const RuneGLCompactInput *input) {
    return r && !r->drawing && rune_compact_set(&r->compact, input);
}

int rune_gl_trim_compact(RuneGL *r, size_t glyphs, size_t styles) {
    if (!r || r->drawing || r->compact.input.run_count) return 0;
    size_t v = r->compact.vertex_capacity, s = r->compact.style_capacity;
    if (rune_upload_trim(&r->compact_cooldown, v, glyphs, 256) ||
        (s >= 4 * 64 && styles <= s / 4)) {
        r->compact_cooldown = (RuneGLUploadCooldown){0};
        rune_compact_free_buffers(&r->gl, &r->compact);
        return 1;
    }
    return 0;
}

void rune_gl_prepare_compact_capacity(RuneGL *r, size_t glyphs) {
    if (!r || r->drawing || r->compact.input.run_count) return;
    if (rune_upload_demand(&r->compact_cooldown, r->compact.vertex_capacity, glyphs)) {
        rune_compact_free_buffers(&r->gl, &r->compact);
    }
}

void rune_gl_glyph_observer(RuneGL *r, RuneGLGlyphObserver observer, void *user) {
    if (!r || r->drawing) return;
    r->glyph_observer = observer;
    r->glyph_user = user;
}

RuneGLInstanceReceipt rune_gl_instance_receipt(const RuneGL *r) {
    return r ? r->receipt : (RuneGLInstanceReceipt){0};
}

void rune_gl_instance_spans(RuneGL *r, uint64_t generation, const uint32_t *pairs, size_t count) {
    if (!r || r->drawing) return;
    r->span_generation = generation;
    r->instance_spans = pairs;
    r->instance_span_count = count;
}

static int can_patch_instances(const RuneGL *r, uint64_t generation, size_t count, size_t needed) {
    if (!generation || r->receipt.generation != generation || r->receipt.capacity < needed ||
        r->instance_span_count > count || (r->instance_span_count && !r->instance_spans)) return 0;
    size_t previous = 0, covered = r->receipt.count;
    for (size_t i = 0; i < r->instance_span_count; ++i) {
        size_t start = r->instance_spans[2*i], length = r->instance_spans[2*i + 1];
        if (!length || start < previous || start > count || length > count - start) return 0;
        previous = start + length;
        if (start <= covered && previous > covered) covered = previous;
    }
    // A growing frame must initialize every new slot.
    return covered >= count;
}

static void prepare_root(RuneGL *r, int width, int height, GLint *destination, GLint *read_framebuffer) {
    const RuneGLAPI *gl = &r->gl;
    gl->GetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, destination);
    gl->GetIntegerv(GL_READ_FRAMEBUFFER_BINDING, read_framebuffer);
    gl->Viewport(0, 0, width, height);
    gl->Disable(GL_DEPTH_TEST);
    gl->Disable(GL_STENCIL_TEST);
    gl->Disable(GL_SCISSOR_TEST);
    gl->Disable(GL_CULL_FACE);
    gl->Disable(GL_RASTERIZER_DISCARD);
    gl->BindSampler(0, 0);
    gl->BindSampler(1, 0);
    gl->ColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
    if (!r->es) gl->Disable(GL_FRAMEBUFFER_SRGB);
    prepare_unpack(gl, 0);
}

/* Draw layer interiors once into their normal attachments while recording
 * direct roots. A static run then samples the detached target on every pose. */
static int collect_stationary_pose(RuneGL *r, const void *instances, int width, int height, int srgb,
                                   char *error, size_t size) {
    RuneGLPose *p = &r->pose;
    if (!rune_layers_frame(r->layers, width, height, srgb, 1, error, size) ||
        !rune_layers_plan(r->layers, instances, p->total, width, height, error, size)) return 0;
    if (!rune_layers_pose_allocate(r->layers, p->stationary_count))
        return fail(error, size, "Cannot allocate Rune pose targets");
    rune_layers_cache_begin(r->layers, NULL, 0);
    rune_layers_damage_clip(r->layers, 0, 0, -1, -1);
    size_t first = 0, start = 0, depth = 0, next = 0;
    for (size_t i = 0; i <= p->total; ++i) {
        float marker[36];
        const float *instance = i == p->total ? NULL : (const float *)instances + i * 32;
        int kind = instance ? rune_production_marker(instance, marker) : 0;
        if (!kind && i != p->prefix_end && i != p->retained_end && i != p->total) continue;
        p->collecting = !depth;
        draw_visible_batch(r, instances, 1, width, height, srgb, depth > 0, first, i - first);
        p->collecting = 0;
        first = i;
        if (!kind) continue;
        if (kind == 8) {
            if (!depth) start = i;
            ++depth;
        }
        if (kind == 9 && depth == 1) {
            if (!rune_layers_pose_close(r->layers, next, error, size)) return 0;
            collect_pose_run(r, instances, 0, (RuneGLImageView){0}, start, 0);
            if (p->refused) return fail(error, size, "Cannot record Rune stationary layer");
            RuneGLPoseRun *run = &p->runs[p->used - 1];
            run->stationary = ++next;
            run->count = i + 1 - start;
        } else if (!rune_layers_frame_marker(r->layers, kind, marker, instance, error, size)) return 0;
        if (kind == 9) --depth;
        first = i + 1;
    }
    return next == p->stationary_count && rune_layers_pose_ready(r->layers, next);
}

static int collect_pose(RuneGL *r, const void *instances, int width, int height, int srgb,
                        char *error, size_t size) {
    RuneGLPose *p = &r->pose;
    p->width = width;
    p->height = height;
    p->srgb = srgb;
    p->used = 0;
    p->refused = 0;
    p->stationary_count = 0;
    size_t depth = 0;
    for (size_t i = 0; i < p->total; ++i) {
        const float *q = (const float *)instances + i * 32;
        const float kind = q[17];
        if (kind == 12 || kind == 13 || (kind == 8 && q[19] == 7))
            return fail(error, size, "Effects cannot be retained in a Rune pose");
        if (depth && (i == p->prefix_end || i == p->retained_end))
            return fail(error, size, "Rune pose splits a stationary scope");
        if (kind != 8 && kind != 9) continue;
        if (i >= p->prefix_end && i < p->retained_end)
            return fail(error, size, "Rune pose contains a moving layer");
        if (kind == 8) {
            if (!depth) ++p->stationary_count;
            ++depth;
        } else if (depth) --depth;
        else return fail(error, size, "Unexpected Rune pose layer end");
    }
    if (depth) return fail(error, size, "Unbalanced Rune pose layer");
    if (p->stationary_count) {
        if (!collect_stationary_pose(r, instances, width, height, srgb, error, size)) return 0;
    } else {
        p->collecting = 1;
        draw_visible_batch(r, instances, 1, width, height, srgb, 0, 0, p->prefix_end);
        draw_visible_batch(r, instances, 1, width, height, srgb, 0, p->prefix_end, p->retained_end - p->prefix_end);
        draw_visible_batch(r, instances, 1, width, height, srgb, 0, p->retained_end, p->total - p->retained_end);
        p->collecting = 0;
    }
    if (p->refused) return fail(error, size, "Cannot retain Rune pose bindings");
    if (r->check_errors && !check_gl(&r->gl, "Preparing Rune pose", error, size)) return 0;
    if (!p->total && !r->receipt.generation) r->receipt.generation = 1;
    p->generation = r->receipt.generation;
    return 1;
}

int rune_gl_draw_pose(RuneGL *r, const float clear[4], const float projection[4],
                      const uint32_t scissor[4], const uint32_t *slots, const void *patches, size_t count,
                      char *error, size_t size) {
    if (!r || !clear || !projection || !scissor || count > 2 || (count && (!slots || !patches)) ||
        !isfinite(projection[0]) || !isfinite(projection[1]) || projection[2] != 0 || projection[3] != 0)
        return fail(error, size, "Invalid Rune pose input");
    RuneGLPose *p = &r->pose;
    if (!rune_gl_pose_armed(r, p->width, p->height, p->srgb))
        return fail(error, size, "Stale Rune pose bindings");
    for (size_t i = 0; i < count; ++i) {
        uint32_t slot = slots[i];
        if (slot >= p->total || (slot >= p->prefix_end && slot < p->retained_end) ||
            (i && slot == slots[0])) return fail(error, size, "Invalid Rune pose chrome slot");
        if (p->stationary_count) {
            for (size_t j = 0; j < p->used; ++j) {
                const RuneGLPoseRun *run = &p->runs[j];
                if (run->stationary && slot >= run->start && slot - run->start < run->count)
                    return fail(error, size, "Cannot patch an isolated Rune pose target");
            }
        }
    }
    const RuneGLAPI *gl = &r->gl;
    GLint destination = 0, previous_read = 0;
    prepare_root(r, p->width, p->height, &destination, &previous_read);
    r->damage.valid = 0;
    r->last_damage = -1;
    r->opaque_root = clear[3] >= 1.0f;
    r->drawing = 1;
    if (count) {
        gl->BindBuffer(GL_ARRAY_BUFFER, r->instance_buffers[r->instance_slot]);
        for (size_t i = 0; i < count; ++i) {
            gl->BufferSubData(GL_ARRAY_BUFFER, (GLintptr)((size_t)slots[i] * 128), 128,
                              (const uint8_t *)patches + i * 128);
        }
        if (++r->receipt.generation == 0) ++r->receipt.generation;
        p->generation = r->receipt.generation;
    }
    int success = rune_layers_frame(r->layers, p->width, p->height, p->srgb, 1, error, size);
    if (success) {
        rune_layers_cache_begin(r->layers, NULL, 0);
        rune_layers_clear_root(r->layers, clear, r->glyphs.texture);
        uint32_t width = (uint32_t)p->width, height = (uint32_t)p->height;
        uint32_t x = scissor[0] < width ? scissor[0] : width, y = scissor[1] < height ? scissor[1] : height;
        uint32_t w = scissor[2] < width - x ? scissor[2] : width - x;
        uint32_t h = scissor[3] < height - y ? scissor[3] : height - y;
        int scissored = 0;
        for (size_t i = 0; i < p->used; ++i) {
            RuneGLPoseRun run = p->runs[i];
            if (run.stationary) {
                if (scissored) { gl->Disable(GL_SCISSOR_TEST); scissored = 0; }
                p->projection = NULL;
                if (!rune_layers_pose_composite(r->layers, run.stationary - 1)) {
                    success = fail(error, size, "Missing Rune pose target");
                    break;
                }
                continue;
            }
            if (r->ground_cleared && p->prefix_end && !run.start && run.count) {
                ++run.start;
                if (!--run.count) continue;
            }
            int moving = run.start >= p->prefix_end && run.start < p->retained_end;
            if (moving && (!w || !h)) continue;
            if (moving != scissored) {
                scissored = moving;
                if (moving) {
                    gl->Enable(GL_SCISSOR_TEST);
                    gl->Scissor((GLint)x, (GLint)(height - y - h), (GLsizei)w, (GLsizei)h);
                } else gl->Disable(GL_SCISSOR_TEST);
            }
            p->projection = moving ? projection : NULL;
            p->lcd = run.lcd;
            draw_bound_batch(r, NULL, run.glyph, run.image, 1, p->width, p->height, p->srgb, 0, run.start, run.count);
        }
        p->projection = NULL;
        if (scissored) gl->Disable(GL_SCISSOR_TEST);
        if (success) success = rune_layers_present(r->layers, (GLuint)destination, error, size);
        if (success && r->check_errors) success = check_gl(gl, "Drawing Rune pose", error, size);
    }
    r->drawing = 0;
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)destination);
    gl->BindFramebuffer(GL_READ_FRAMEBUFFER, (GLuint)previous_read);
    if (!success) rune_gl_disarm_pose(r);
    return success;
}

uint32_t rune_gl_effect_target(const RuneGL *r, int *in_layer) {
    return rune_layers_effect_target(r ? r->layers : NULL, in_layer);
}

void rune_gl_effect_scissor(const RuneGL *r, uint32_t out[4]) {
    if (r && out) memcpy(out, r->effect_scissor, sizeof r->effect_scissor);
}

/* For a partial frame cut both the sampled/committed texels and the
 * compositor's scissor to this one redraw region. The callback may replace
 * arbitrary GL state, so the caller re-arms its damage scissor afterwards. */
static int draw_effect(RuneGL *r, const void *instance, size_t index, const RuneDamageRect *damage,
                       char *error, size_t capacity) {
    float scoped[32];
    if (damage) {
        memcpy(scoped, instance, sizeof scoped);
        scoped[24] = fmaxf(scoped[24], (float)damage->left);
        scoped[25] = fmaxf(scoped[25], (float)damage->top);
        scoped[26] = fminf(scoped[26], (float)damage->right);
        scoped[27] = fminf(scoped[27], (float)damage->bottom);
        instance = scoped;
    }
    GLuint framebuffer = 0, backdrop = 0;
    int clip[4];
    if (!rune_layers_effect_begin(r->layers, instance, &framebuffer, &backdrop, clip, error, capacity)) return 0;
    if (!framebuffer) return 1;
    int x, y, width, height;
    rune_layers_target_geometry(r->layers, &x, &y, &width, &height);
    const float *p = instance;
    int x0 = (int)fminf(width, fmaxf(0, floorf(p[24]) - x));
    int y0 = (int)fminf(height, fmaxf(0, floorf(p[25]) - y));
    int x1 = (int)fminf(width, fmaxf(x0, ceilf(p[26]) - x));
    int y1 = (int)fminf(height, fmaxf(y0, ceilf(p[27]) - y));
    r->effect_scissor[0] = (uint32_t)x0;
    r->effect_scissor[1] = (uint32_t)y0;
    r->effect_scissor[2] = (uint32_t)(x1 - x0);
    r->effect_scissor[3] = (uint32_t)(y1 - y0);
    r->gl.Enable(GL_SCISSOR_TEST);
    r->gl.Scissor(x0, height - y1, x1 - x0, y1 - y0);
    int commit = r->effect_hook(r->effect_user, index, framebuffer, backdrop, width, height, x, y);
    rune_layers_effect_end(r->layers, clip, commit);
    if (!commit) return fail(error, capacity, "Rune custom GPU effect failed");
    return 1;
}

// A cull unit either contains a complete top-level scope or no part of
// it. Rebuild the whole isolated source, including any nested targets.
// The final composite alone is clipped to the current retained region.
static int draw_damage_layer_run(RuneGL *r, const void *instances, RuneGLDamageRun run,
                                 const RuneGLSurfaceDraw *draws, size_t draw_count,
                                 int width, int height, int srgb, RuneDamageRect rect,
                                 char *error, size_t capacity) {
    const RuneGLAPI *gl = &r->gl;
    const size_t end = (size_t)run.first + run.count;
    size_t first = run.first, surface = 0;
    int depth = 0;
    for (size_t i = first; i <= end; ++i) {
        if (surface < draw_count && (i == end || draws[surface].before_instance <= i)) {
            draw_batch(r, instances, 1, width, height, srgb, depth > 0, first, i - first);
            first = i;
            int x = 0, y = 0, w = width, h = height;
            rune_layers_target_geometry(r->layers, &x, &y, &w, &h);
            gl->Viewport(0, 0, w, h);
            do {
                if (!rune_surfaces_draw(r->surfaces, w, h, x, y, rune_layers_additive(r->layers),
                                        &draws[surface++], error, capacity)) return 0;
            } while (surface < draw_count && (i == end || draws[surface].before_instance <= i));
        }
        if (i == end) break;
        const void *instance = (const uint8_t *)instances + i * 128;
        float marker[36];
        const int kind = rune_production_marker(instance, marker);
        if (!kind) continue;
        draw_batch(r, instances, 1, width, height, srgb, depth > 0, first, i - first);
        if (kind == 13) {
            if (r->effect_hook && !draw_effect(r, instance, i, depth ? NULL : &rect, error, capacity)) return 0;
        } else {
            if (kind != 8 && kind != 9)
                return fail(error, capacity, "Unsafe filter in a Rune layer damage run");
            if (kind == 9 && !depth)
                return fail(error, capacity, "Unexpected end of Rune layer damage run");
            /* Damage draws use the same resident cache as a whole draw.
             * clip_composite restricts root writes to the dirty rectangle.
             * Tiled layers are excluded by the plan admission check. */
            const int cached = kind == 8 && ((const float *)instance)[19] == 1.0f;
            if (kind == 8 && (rune_layers_should_skip(r->layers, instance) ||
                              (cached && rune_layers_cache_composite(r->layers, marker, instance)))) {
                size_t stop = matching_layer_end(instances, i, end);
                if (stop == end) return fail(error, capacity, "Unbalanced Rune damage layer");
                while (surface < draw_count && draws[surface].before_instance <= stop) ++surface;
                i = stop;
            } else {
                gl->Disable(GL_SCISSOR_TEST);
                if (!rune_layers_frame_marker(r->layers, kind, marker, instance, error, capacity)) return 0;
                depth += kind == 8 ? 1 : -1;
            }
        }
        if (!depth) {
            gl->Enable(GL_SCISSOR_TEST);
            gl->Scissor(rect.left, height - rect.bottom, rect.right - rect.left, rect.bottom - rect.top);
        }
        first = i + 1;
    }
    if (depth) return fail(error, capacity, "Unclosed Rune layer damage run");
    draw_batch(r, instances, 1, width, height, srgb, 0, first, end - first);
    return 1;
}

static int render(RuneGL *r, int production, int width, int height, const float *clear, int srgb_blend,
                  const void *instances, size_t count,
                  const uint8_t *glyphs, int gw, int gh, const uint8_t *images, int iw, int ih,
                  const RuneGLSurfaceDraw *draws, size_t draw_count, char *error, size_t size) {
    size_t stride = production ? 128 : PRIMITIVE_BYTES;
    if (!r || !clear || (count && !instances) || count > INT_MAX || count > PTRDIFF_MAX / stride) {
        return fail(error, size, "Invalid Rune instance data or clear color");
    }
    if (r->drawing) return fail(error, size, "Cannot submit nested frames on the same Rune GL renderer");
    if (production && !r->production) return fail(error, size, "Rune frame shaders are not configured");
    if (!production && !r->program) return fail(error, size, "Rune reference shaders are not configured");
    if (draw_count && (!draws || !r->surfaces)) return fail(error, size, "Missing Rune surface data or shaders");
    int max = r->max_texture_size;
    if (width <= 0 || height <= 0 || gw <= 0 || gh <= 0 || iw <= 0 || ih <= 0 ||
        width > max || height > max || gw > max || gh > max || iw > max || ih > max) {
        return fail(error, size, "Frame or atlas dimensions exceed GL texture limits");
    }

    r->opaque_root = clear[3] >= 1.0f;
    // Destination-out video masks invalidate the opaque LCD text assumption.
    for (size_t i = 0; r->opaque_root && i < draw_count; ++i)
        if (draws[i].uniforms[7][0] < 0) r->opaque_root = 0;
    const RuneGLAPI *gl = &r->gl;
    GLint destination = 0, read_framebuffer = 0;
    const int preparing = r->pose.pending;
    r->pose.pending = 0;
    r->pose.generation = 0;
    if (preparing && (!production || draw_count || r->pose.total != count ||
                      r->springs.tracks || r->springs.ids))
        return fail(error, size, "Invalid Rune retained pose stream");
    prepare_root(r, width, height, &destination, &read_framebuffer);
    if (glyphs || images) r->damage.valid = 0;
    // A caller-owned atlas can be published before the shader is configured.
    // Preserve its physical format during replay and pick conversion per page.
    GLenum image_format = production && !images && r->images.internal_format
        ? r->images.internal_format
        : (production ? r->plain_image_pages : srgb_blend) ? GL_RGBA8 : GL_SRGB8_ALPHA8;
    int glyph_resized = gw != r->glyphs.width || gh != r->glyphs.height || GL_R8 != r->glyphs.internal_format;
    if (!set_atlas(gl, &r->glyphs, GL_TEXTURE0, gw, gh, GL_R8, GL_RED, glyphs, error, size) ||
        !set_atlas(gl, &r->images, GL_TEXTURE1, iw, ih, image_format,
                   GL_RGBA, images, error, size)) return 0;
    if (glyph_resized && r->glyph_fill_attached == r->glyphs.texture) r->glyph_fill_attached = 0;
    int spring_frame = production && r->springs.tracks && r->springs.ids;
    const int compact = r->compact.input.run_count > 0;
    if (r->image_span_count && (!production || preparing || spring_frame || count != r->image_wide_count))
        return fail(error, size, "Image upload layout does not match the submitted scene");
    if (compact && (!production || preparing || spring_frame || count != r->compact.input.wide_count))
        return fail(error, size, "Compact glyph layout does not match the submitted scene");
    r->page_batches_active = production && !preparing && !spring_frame &&
        r->page_batches && r->page_batch_length == count;
    r->pinned_active = production && !preparing && !spring_frame && r->pinned_runs && r->pinned_length == count;
    r->cover_active = production && !spring_frame && r->covered_by && r->cover_count == count;
    int retained = spring_frame && r->reuse_spring_instances && count == r->spring_instance_count;
    r->reuse_spring_instances = 0;
    r->spring_instance_count = 0;
    RuneDamageRect rects[8];
    int damage = -1;
    if ((r->image_region_changed && !r->damage_plan.verified_images) ||
        (r->glyph_region_changed && !r->damage_plan.verified_glyphs))
        r->damage.valid = 0;
    r->image_region_changed = r->glyph_region_changed = 0;
    if (production && !preparing && r->damage_enabled && (!draw_count || r->damage_plan.surface_plan) && !spring_frame &&
        (!r->effect_hook || r->damage_plan.active)) {
        if (r->damage_external != r->damage_plan.active) {
            rune_damage_release(&r->damage);
            r->damage_external = r->damage_plan.active;
        }
        if (r->damage_external) {
            damage = rune_damage_apply(&r->damage, instances, count, width, height, clear, srgb_blend,
                                       r->damage_plan.previous, r->damage_plan.previous_count,
                                       r->damage_plan.edges, r->damage_plan.count,
                                       r->damage_plan.supplied_runs, rects);
            if (r->damage_plan.supplied_runs && r->damage_plan.instance_count != count) damage = -1;
            if (draw_count && r->damage_plan.surface_plan == 2 &&
                (r->damage_plan.backdrop_epoch || r->damage_plan.present_count || r->tile_job_count ||
                 count > UINT32_MAX)) damage = -1;
            /* Never trust fallback primitive ranges across a compositor slot. */
            if (r->effect_hook && !r->damage_plan.supplied_runs) damage = -1;
            if (r->damage_plan.layer_runs && (!r->damage_plan.supplied_runs ||
                r->damage_plan.present_count || r->damage_plan.backdrop_epoch || r->tile_job_count)) damage = -1;
            if (r->damage_plan.backdrop_epoch && (!r->damage_plan.supplied_runs ||
                rune_layers_backdrop_stats(r->layers).epoch != r->damage_plan.backdrop_epoch)) damage = -1;
        } else {
            damage = rune_damage_plan(&r->damage, instances, count, width, height, clear, srgb_blend, rects);
        }
    } else {
        r->damage.valid = 0;
    }
    uint64_t span_generation = preparing ? 0 : r->span_generation;
    r->span_generation = 0;
    if (count && !retained && damage != 0) {
        size_t needed = count * stride;
        int partial = production && can_patch_instances(r, span_generation, count, needed);
        if (compact) rune_compact_upload(gl, &r->compact);
        /* A trimmed slot already has fresh storage. Rotating here would
         * allocate a second copy of the shrunken buffer on a cold ring. */
        if (!partial && !r->instance_slot_orphaned)
            r->instance_slot = (r->instance_slot + 1) % instance_ring_slots;
        r->instance_slot_orphaned = 0;
        gl->BindBuffer(GL_ARRAY_BUFFER, r->instance_buffers[r->instance_slot]);
        if (partial) {
            for (size_t i = 0; i < r->instance_span_count; ++i) {
                size_t offset = (size_t)r->instance_spans[2*i] * stride;
                size_t length = (size_t)r->instance_spans[2*i + 1] * stride;
                if (compact || r->image_span_count)
                    write_wide_instances(r, instances, offset / stride, length / stride);
                else
                    gl->BufferSubData(GL_ARRAY_BUFFER, (GLintptr)offset, (GLsizeiptr)length,
                                      (const uint8_t *)instances + offset);
            }
        } else {
            if (needed > r->instance_capacities[r->instance_slot]) {
                size_t cap = rune_upload_instance_growth(r->instance_capacities[r->instance_slot], needed);
                gl->BufferData(GL_ARRAY_BUFFER, (GLsizeiptr)cap, NULL, GL_STREAM_DRAW);
                r->instance_capacities[r->instance_slot] = cap;
            }
            if (compact || r->image_span_count) write_wide_instances(r, instances, 0, count);
            else gl->BufferSubData(GL_ARRAY_BUFFER, 0, (GLsizeiptr)needed, instances);
        }
        if (++r->receipt.generation == 0) ++r->receipt.generation;
        r->receipt.capacity = production ? r->instance_capacities[r->instance_slot] : 0;
        r->receipt.count = production ? count : 0;
        r->receipt.partial = partial;
    }
    if (preparing) {
        r->drawing = 1;
        int armed = collect_pose(r, instances, width, height, srgb_blend, error, size);
        r->drawing = 0;
        if (!r->es) gl->Disable(GL_FRAMEBUFFER_SRGB);
        gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)destination);
        gl->BindFramebuffer(GL_READ_FRAMEBUFFER, (GLuint)read_framebuffer);
        if (!armed) rune_gl_disarm_pose(r);
        return armed;
    }
    int checking = 0, scrolled = 0;
    int compare = damage > 0 && r->loop_check.device && !r->capture_load && !rune_layers_floating_root(r->layers);
    r->drawing = 1;
    r->atlas_stats = (RuneGLBlurAtlasStats){0};
    int use_atlas = production && r->atlas_run_count && !r->pose.collecting && !r->springs.tracks;
    if (!use_atlas && r->layers) {
        rune_layers_atlas_resize(r->layers, 0);
        if (r->atlas_buffer) gl->DeleteBuffers(1, &r->atlas_buffer);
        r->atlas_buffer = 0; r->atlas_buffer_bytes = 0;
    }
    int success = rune_layers_frame(r->layers, width, height, srgb_blend, production, error, size);
    if (!success) goto done;

    if (damage > 0 && r->damage_plan.present_count) {
        scrolled = !r->effect_hook && !r->capture_load && !r->damage_plan.backdrop_epoch;
        for (int i = 0; i < r->damage_plan.present_count && scrolled; i++) {
            const int32_t *p = r->damage_plan.present + i * 4;
            if (p[0] < 0 || p[1] < 0 || p[2] > width || p[3] > height || p[2] <= p[0] || p[3] <= p[1])
                scrolled = 0;
        }
        if (scrolled) scrolled = rune_layers_scroll(r->layers, r->damage_plan.scroll,
                                                   r->damage_plan.edges, damage);
        if (!scrolled) damage = -1;
    }
    if (damage >= 0) {
        if (r->damage_plan.layer_runs) {
            success = rune_layers_plan(r->layers, instances, count, width, height, error, size);
            if (!success) goto done;
        }
        rune_layers_cache_begin(r->layers, NULL, 0);
        gl->Enable(GL_SCISSOR_TEST);
        size_t next_run = 0;
        int redraw = compare && r->loop_check.spoil ? 0 : damage;
        for (int i = 0; i < redraw; i++) {
            RuneDamageRect rect = rects[i];
            if (r->damage_plan.layer_runs)
                rune_layers_damage_clip(r->layers, rect.left, rect.top, rect.right, rect.bottom);
            gl->Scissor(rect.left, height - rect.bottom, rect.right - rect.left, rect.bottom - rect.top);
            rune_layers_clear_root(r->layers, clear, r->glyphs.texture);
            if (draw_count && r->damage_plan.surface_plan == 2) {
                /* A surface can be the only visible item in this region.
                 * Empty instance runs would otherwise clear it entirely. */
                RuneGLDamageRun run = { .first = 0, .count = (uint32_t)count, .rect = (uint32_t)i };
                success = draw_damage_layer_run(r, instances, run, draws, draw_count, width, height,
                                                srgb_blend, rect, error, size);
                if (!success) {
                    gl->Disable(GL_SCISSOR_TEST);
                    rune_layers_damage_clip(r->layers, 0, 0, -1, -1);
                    goto done;
                }
                continue;
            }
            if (r->damage_plan.supplied_runs) {
                while (next_run < r->damage_plan.run_count && r->damage_plan.runs[next_run].rect == (uint32_t)i) {
                    RuneDamageRect rect = rects[i];
                    RuneGLDamageRun run = r->damage_plan.runs[next_run++];
                    if (r->damage_plan.run_clips) {
                        const int32_t *clip = r->damage_plan.run_clips + (next_run - 1) * 4;
                        if (clip[0] > rect.left) rect.left = clip[0];
                        if (clip[1] > rect.top) rect.top = clip[1];
                        if (clip[2] < rect.right) rect.right = clip[2];
                        if (clip[3] < rect.bottom) rect.bottom = clip[3];
                        if (rect.right <= rect.left || rect.bottom <= rect.top) continue;
                        gl->Scissor(rect.left, height - rect.bottom, rect.right - rect.left, rect.bottom - rect.top);
                        if (r->damage_plan.layer_runs)
                            rune_layers_damage_clip(r->layers, rect.left, rect.top, rect.right, rect.bottom);
                    }
                    if (r->damage_plan.layer_runs) {
                        success = draw_damage_layer_run(r, instances, run, NULL, 0, width, height, srgb_blend,
                                                        rect, error, size);
                        if (!success) {
                            gl->Disable(GL_SCISSOR_TEST);
                            rune_layers_damage_clip(r->layers, 0, 0, -1, -1);
                            goto done;
                        }
                        continue;
                    }
                    if (r->damage_plan.backdrop_epoch && run.count == 1) {
                        const void *item = (const uint8_t *)instances + (size_t)run.first * 128;
                        float marker[36];
                        if (rune_production_marker(item, marker) == 12) {
                            success = rune_layers_cached_backdrop(r->layers, instances, item, marker,
                                                                  rect.left, rect.top, rect.right, rect.bottom,
                                                                  error, size);
                            if (!success) { gl->Disable(GL_SCISSOR_TEST); goto done; }
                            continue;
                        }
                    }
                    size_t from = run.first, end = from + run.count;
                    if (r->effect_hook) {
                        for (size_t j = from; j < end; ++j) {
                            const float *item = (const float *)((const uint8_t *)instances + j * 128);
                            /* Production kind 12 is effect (reference marker 13). */
                            if (item[17] != 12.0f) continue;
                            draw_batch(r, instances, 1, width, height, srgb_blend, 0, from, j - from);
                            success = draw_effect(r, item, j, &rect, error, size);
                            if (!success) { gl->Disable(GL_SCISSOR_TEST); goto done; }
                            gl->Enable(GL_SCISSOR_TEST);
                            gl->Scissor(rect.left, height - rect.bottom, rect.right - rect.left, rect.bottom - rect.top);
                            from = j + 1;
                        }
                    }
                    draw_batch(r, instances, 1, width, height, srgb_blend, 0, from, end - from);
                }
                continue;
            }
            RuneDamageRange ranges[8];
            int used = rune_damage_ranges(&r->damage, rect, ranges);
            for (int j = 0; j < used; ++j) {
                draw_batch(r, instances, 1, width, height, srgb_blend, 0, ranges[j].first, ranges[j].count);
            }
        }
        gl->Disable(GL_SCISSOR_TEST);
        if (r->damage_plan.layer_runs) rune_layers_damage_clip(r->layers, 0, 0, -1, -1);
        if (!compare) goto present;
        r->loop_check.submitted = -1;
        if (!rune_gl_readback_copy(r->loop_check.device, r->loop_check.kept,
                                   rune_layers_check_root(r->layers), NULL, 0) ||
            !rune_layers_begin_check(r->layers)) goto present;
        checking = 1;
    }
    if (r->capture_load) {
        rune_layers_load_root(r->layers, (GLuint)destination);
        success = check_gl(gl, "Loading Rune capture target", error, size);
        if (!success) goto done;
    } else {
        rune_layers_clear_root(r->layers, clear, r->glyphs.texture);
    }
    if (production) {
        success = rune_layers_plan(r->layers, instances, count, width, height, error, size);
        if (!success) goto done;
        rune_layers_cache_begin(r->layers, r->tile_jobs, r->tile_job_count);
        if (use_atlas && !prepare_blur_atlas(r, srgb_blend, count, error, size)) {
            success = 0;
            goto done;
        }
    }

    /* Preserve painter order while keeping all adjacent UI primitives in one
     * instanced draw. Marker transforms apply to the intervening draws only. */
    size_t first = production && !spring_frame && !draw_count && r->ground_cleared && count ? 1 : 0;
    size_t surface = 0, tile_cursor = 0, cutout_cursor = 0, atlas_cursor = r->atlas_composites;
    int depth = 0;
    for (size_t i = first; i <= count; i++) {
        /* The Metal host flushes any remaining surface at end-of-frame, including
         * callers using UINT32_MAX as the final insertion point. */
        if (surface < draw_count && (i == count || draws[surface].before_instance <= i)) {
            draw_batch(r, instances, production, width, height, srgb_blend, depth > 0, first, i - first);
            first = i;
            int origin_x = 0, origin_y = 0, w = width, h = height;
            if (production) rune_layers_target_geometry(r->layers, &origin_x, &origin_y, &w, &h);
            gl->Viewport(0, 0, w, h);
            do {
                if (!rune_surfaces_draw(r->surfaces, w, h, origin_x, origin_y, production && rune_layers_additive(r->layers),
                                        &draws[surface], error, size)) {
                    success = 0;
                    goto done;
                }
                surface++;
            } while (surface < draw_count && (i == count || draws[surface].before_instance <= i));
        }
        if (i == count) break;
        const void *instance = (const uint8_t *)instances + i * stride;
        float translated[36];
        const float *marker = instance;
        int kind;
        if (production) {
            kind = rune_production_marker(instance, translated);
            if (!kind) continue;
            marker = translated;
        } else {
            float k = marker[17]; /* RuneRef params.y */
            if (k != 8 && k != 9 && k != 12 && k != 13) continue;
            kind = (int)k;
        }
        draw_batch(r, instances, production, width, height, srgb_blend, depth > 0, first, i - first);
        if (production && kind == 9 && !depth) {
            first = i + 1;
            continue;
        }
        int skip = production && kind == 8 && rune_layers_should_skip(r->layers, instance);
        while (tile_cursor < r->tile_job_count && r->tile_jobs[tile_cursor].marker < i) ++tile_cursor;
        int tiled = production && kind == 8 && tile_cursor < r->tile_job_count && r->tile_jobs[tile_cursor].marker == i;
        if (production && kind == 8 && (skip || tiled || rune_layers_cache_composite(r->layers, marker, instance))) {
            size_t end = matching_layer_end(instances, i, count);
            if (end == count && skip) {
                /* The planner hid an unclosed suffix. Keep earlier draws. */
                first = count;
                break;
            }
            if (end == count) {
                success = fail(error, size, "Unclosed Rune GL layer");
                goto done;
            }
            if (tiled && !skip) {
                success = draw_tiles(r, instances, marker, instance, &tile_cursor, i, end,
                                     width, height, srgb_blend, error, size);
                if (!success) goto done;
            }
            while (surface < draw_count && draws[surface].before_instance <= end) ++surface;
            i = end;
            first = end + 1;
            continue;
        }
        if (kind == 8 && use_atlas) {
            while (atlas_cursor < r->atlas_run_count && r->atlas_runs[12 * atlas_cursor + 5] < i) ++atlas_cursor;
            if (atlas_cursor < r->atlas_run_count) {
                const uint32_t *op = r->atlas_runs + 12 * atlas_cursor;
                if (op[5] == i && (surface == draw_count || draws[surface].before_instance > op[6])) {
                    if (!draw_atlas_batch(r, op, 2 + (size_t)op[1], 4)) {
                        success = fail(error, size, "Missing Rune blur atlas");
                        goto done;
                    }
                    i = op[6];
                    first = i + 1;
                    ++atlas_cursor;
                    continue;
                }
            }
        }
        if (production && kind == 8 && r->cutout_count && !r->pose.collecting && !r->springs.tracks) {
            while (cutout_cursor < r->cutout_count && r->cutout_records[32 * cutout_cursor] < i)
                ++cutout_cursor;
            if (cutout_cursor < r->cutout_count) {
                const uint32_t *record = r->cutout_records + 32 * cutout_cursor;
                size_t leaf = record[1];
                if (record[0] == i && leaf > i && leaf - i <= 4 && leaf < count && leaf - i < count - leaf) {
                    size_t end = leaf + (leaf - i);
                    if (surface == draw_count || draws[surface].before_instance > end) {
                        GLuint texture = page_texture(&r->image_pages, record[2], r->images.texture, r->empty_image);
                        RuneGLImageView image = image_view(r, 1, record[2], texture);
                        rune_production_cutout(r->cutout_program, record + 4);
                        draw_pipeline(r, instances, r->glyphs.texture, image, 1, width, height, srgb_blend,
                                      depth > 0, leaf, 1, draw_cutout);
                        i = end;
                        first = end + 1;
                        ++cutout_cursor;
                        continue;
                    }
                }
            }
        }
        int inline_clip[4];
        if (production && kind == 8 && rune_layers_inline_clip(r->layers, instance, inline_clip)) {
            size_t end = i + 1;
            while (end < count) {
                const float *item = (const float *)((const uint8_t *)instances + end * stride);
                if (item[17] == 9 || item[17] == 12 || item[17] == 13) break;
                ++end;
            }
            if (end < count && ((const float *)((const uint8_t *)instances + end * stride))[17] == 9 &&
                (surface == draw_count || draws[surface].before_instance > end)) {
                if (inline_clip[2] > 0 && inline_clip[3] > 0) {
                    gl->Scissor(inline_clip[0], inline_clip[1], inline_clip[2], inline_clip[3]);
                    gl->Enable(GL_SCISSOR_TEST);
                    draw_batch(r, instances, 1, width, height, srgb_blend, depth > 0, i + 1, end - i - 1);
                    gl->Disable(GL_SCISSOR_TEST);
                }
                i = end;
                first = end + 1;
                continue;
            }
        }
        if (production && kind == 13 && r->effect_hook) {
            success = draw_effect(r, instance, i, NULL, error, size);
            if (!success) goto done;
        } else if (kind != 13) {
            success = production ? rune_layers_frame_marker(r->layers, kind, marker, instance, error, size)
                                 : rune_layers_marker(r->layers, kind, marker, error, size);
            if (!success) goto done;
        }
        if (kind == 8) depth++;
        if (kind == 9) depth--;
        first = i + 1;
    }
    draw_batch(r, instances, production, width, height, srgb_blend, depth > 0, first, count - first);
present:
    if (checking) {
        if (rune_gl_readback_copy(r->loop_check.device, r->loop_check.whole,
                                  rune_layers_check_root(r->layers), NULL, 0))
            r->loop_check.submitted = 1;
        rune_layers_end_check(r->layers);
        checking = 0;
    }
    success = rune_layers_present(r->layers, (GLuint)destination, error, size);
    if (success && r->check_errors) success = check_gl(gl, "Drawing Rune frame", error, size);
    if (success) rune_surfaces_prune(r->surfaces, draws, draw_count);
done:
    if (checking) rune_layers_end_check(r->layers);
    if (!success || !scrolled) rune_layers_scroll_idle(r->layers, success && damage >= 0);
    r->last_scroll = success && scrolled ? r->damage_plan.scroll : (RuneGLScrollBlit){0};
    r->last_damage = success ? damage : -1;
    if (success && damage > 0) r->frames_since_partial = 0;
    else if (success && r->frames_since_partial < UINT32_MAX) ++r->frames_since_partial;
    for (int i = 0; i < r->last_damage; ++i) {
        int32_t *out = r->last_rects + i * 4;
        out[0] = rects[i].left; out[1] = rects[i].top; out[2] = rects[i].right; out[3] = rects[i].bottom;
    }
    if (success && scrolled) {
        r->last_damage = r->damage_plan.present_count;
        memcpy(r->last_rects, r->damage_plan.present, sizeof(int32_t) * 4 * (size_t)r->last_damage);
    }
    if (!success) r->damage.valid = 0;
    if (success) r->last_instance_bytes = count * stride;
    if (spring_frame && success) r->spring_instance_count = count;
    if (production && !success) {
        rune_layers_cache_clear(r->layers);
        if (!r->es) gl->Disable(GL_FRAMEBUFFER_SRGB);
    }
    r->drawing = 0;
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)destination);
    gl->BindFramebuffer(GL_READ_FRAMEBUFFER, (GLuint)read_framebuffer);
    return success;
}

int rune_gl_render(RuneGL *r, int width, int height, const float *clear, int srgb_blend,
                   const void *instances, size_t count, const uint8_t *glyphs, int gw, int gh,
                   const uint8_t *images, int iw, int ih, char *error, size_t size) {
    return render(r, 0, width, height, clear, srgb_blend, instances, count, glyphs, gw, gh,
                  images, iw, ih, NULL, 0, error, size);
}

int rune_gl_render_surfaces(RuneGL *r, int width, int height, const float *clear, int srgb_blend,
                            const void *instances, size_t count, const uint8_t *glyphs, int gw, int gh,
                            const uint8_t *images, int iw, int ih, const RuneGLSurfaceDraw *draws,
                            size_t draw_count, char *error, size_t size) {
    return render(r, 0, width, height, clear, srgb_blend, instances, count, glyphs, gw, gh,
                  images, iw, ih, draws, draw_count, error, size);
}

int rune_gl_render_frame(RuneGL *r, int width, int height, const float *clear, int srgb_blend,
                         const void *instances, size_t count, const uint8_t *glyphs, int gw, int gh,
                         const uint8_t *images, int iw, int ih, const RuneGLSurfaceDraw *draws,
                         size_t draw_count, char *error, size_t size) {
    return render(r, 1, width, height, clear, srgb_blend, instances, count, glyphs, gw, gh,
                  images, iw, ih, draws, draw_count, error, size);
}
