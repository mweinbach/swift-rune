#include "CRuneGLSurface.h"
#include "gl_api.h"
#include <stdlib.h>
#include <string.h>

// GL query objects belong to their creating context. Resolve into a coherent
// query buffer there, ahead of the existing frame fence. Once signalled the
// receiver only needs to read two words, even if the window has gone idle.
enum {
    timestamp = 0x8E28, counter_bits = 0x8864, query_result = 0x8866,
    query_buffer = 0x9192, query_buffer_binding = 0x9193,
    map_read = 0x01, persistent = 0x40, coherent = 0x80,
    query_count = RuneGLSurfaceTimingSlots * 2
};

struct RuneGLSurfaceTimer {
    const GLubyte *(RUNE_GL_CALL *GetString)(GLenum);
    void (RUNE_GL_CALL *GetIntegerv)(GLenum, GLint *);
    void (RUNE_GL_CALL *GetQueryiv)(GLenum, GLenum, GLint *);
    void (RUNE_GL_CALL *GenQueries)(GLsizei, GLuint *);
    void (RUNE_GL_CALL *DeleteQueries)(GLsizei, const GLuint *);
    void (RUNE_GL_CALL *QueryCounter)(GLuint, GLenum);
    void (RUNE_GL_CALL *GetQueryObjectui64v)(GLuint, GLenum, uint64_t *);
    void (RUNE_GL_CALL *GenBuffers)(GLsizei, GLuint *);
    void (RUNE_GL_CALL *DeleteBuffers)(GLsizei, const GLuint *);
    void (RUNE_GL_CALL *BindBuffer)(GLenum, GLuint);
    void (RUNE_GL_CALL *BufferStorage)(GLenum, GLsizeiptr, const void *, GLbitfield);
    void *(RUNE_GL_CALL *MapBufferRange)(GLenum, GLintptr, GLsizeiptr, GLbitfield);
    GLboolean (RUNE_GL_CALL *UnmapBuffer)(GLenum);
    GLuint buffer, queries[query_count];
    const volatile uint64_t *results;
};

RuneGLSurfaceTimer *rune_gl_surface_timer_create(RuneGLPlaneResolve resolve) {
    if (!resolve) return NULL;
    RuneGLSurfaceTimer *timer = calloc(1, sizeof(*timer));
    if (!timer) return NULL;
#define LOAD(name) do { \
        void *address = resolve("gl" #name); \
        if (!address) goto unsupported; \
        memcpy(&timer->name, &address, sizeof(timer->name)); \
    } while (0)
    LOAD(GetString);
    LOAD(GetIntegerv);
    const char *version = (const char *)timer->GetString(GL_VERSION);
    if (!version || !strncmp(version, "OpenGL ES", 9)) goto unsupported;
    GLint major = 0, minor = 0, bits = 0;
    timer->GetIntegerv(GL_MAJOR_VERSION, &major);
    timer->GetIntegerv(GL_MINOR_VERSION, &minor);
    if (major < 4 || (major == 4 && minor < 4)) goto unsupported;
    LOAD(GetQueryiv);
    timer->GetQueryiv(timestamp, counter_bits, &bits);
    if (bits <= 0 || bits > 64) goto unsupported;
    LOAD(GenQueries);
    LOAD(DeleteQueries);
    LOAD(QueryCounter);
    LOAD(GetQueryObjectui64v);
    LOAD(GenBuffers);
    LOAD(DeleteBuffers);
    LOAD(BindBuffer);
    LOAD(BufferStorage);
    LOAD(MapBufferRange);
    LOAD(UnmapBuffer);
#undef LOAD
    timer->GenQueries(query_count, timer->queries);
    timer->GenBuffers(1, &timer->buffer);
    if (!timer->queries[query_count - 1] || !timer->buffer) goto failed;
    GLint previous = 0;
    timer->GetIntegerv(query_buffer_binding, &previous);
    timer->BindBuffer(query_buffer, timer->buffer);
    const GLbitfield access = map_read | persistent | coherent;
    const GLsizeiptr size = sizeof(uint64_t) * query_count;
    timer->BufferStorage(query_buffer, size, NULL, access);
    timer->results = timer->MapBufferRange(query_buffer, 0, size, access);
    timer->BindBuffer(query_buffer, (GLuint)previous);
    if (timer->results) return timer;
failed:
    rune_gl_surface_timer_destroy(timer, 0);
    return NULL;
unsupported:
    free(timer);
    return NULL;
}

void rune_gl_surface_timer_begin(RuneGLSurfaceTimer *timer, int slot) {
    if (!timer || (unsigned)slot >= RuneGLSurfaceTimingSlots) return;
    timer->QueryCounter(timer->queries[2 * slot], timestamp);
}

void rune_gl_surface_timer_end(RuneGLSurfaceTimer *timer, int slot) {
    if (!timer || (unsigned)slot >= RuneGLSurfaceTimingSlots) return;
    timer->QueryCounter(timer->queries[2 * slot + 1], timestamp);
    GLint previous = 0;
    timer->GetIntegerv(query_buffer_binding, &previous);
    timer->BindBuffer(query_buffer, timer->buffer);
    for (int i = 2 * slot; i < 2 * slot + 2; ++i) {
        uintptr_t offset = (uintptr_t)i * sizeof(uint64_t);
        timer->GetQueryObjectui64v(timer->queries[i], query_result, (uint64_t *)offset);
    }
    timer->BindBuffer(query_buffer, (GLuint)previous);
}

int rune_gl_surface_timer_result(const RuneGLSurfaceTimer *timer, int slot, uint64_t *start_ns, uint64_t *end_ns) {
    if (!timer || (unsigned)slot >= RuneGLSurfaceTimingSlots || !start_ns || !end_ns) return 0;
    uint64_t a = timer->results[2 * slot], b = timer->results[2 * slot + 1];
    if (!b || b < a) return 0;
    *start_ns = a;
    *end_ns = b;
    return 1;
}

void rune_gl_surface_timer_destroy(RuneGLSurfaceTimer *timer, int context_lost) {
    if (!timer) return;
    if (!context_lost) {
        if (timer->results) {
            GLint previous = 0;
            timer->GetIntegerv(query_buffer_binding, &previous);
            timer->BindBuffer(query_buffer, timer->buffer);
            timer->UnmapBuffer(query_buffer);
            timer->BindBuffer(query_buffer, (GLuint)previous);
        }
        timer->DeleteBuffers(1, &timer->buffer);
        timer->DeleteQueries(query_count, timer->queries);
    }
    free(timer);
}
