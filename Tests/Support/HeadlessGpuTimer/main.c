// Native counterpart of tooling/headless/stepper/sinks_tests.rs's failed
// GPU timestamp map. An ES disjoint event invalidates the outstanding pair.
// The fresh query set must recover without waiting on or reusing old ticks.
#include "RuneGLPassTimer.h"
#include "gl_api.h"
#include <assert.h>
#include <string.h>

static GLuint nextQuery = 1, liveQueries;
static GLint elapsedOnly, disjoint, active;
static uint64_t samples[64], tick;

static const GLubyte *RUNE_GL_CALL getString(GLenum query) {
    assert(query == GL_VERSION);
    return (const GLubyte *)"OpenGL ES 3.0 HeadlessTimerTest";
}
static const GLubyte *RUNE_GL_CALL getStringi(GLenum query, GLuint i) {
    assert(query == 0x1f03 && !i);
    return (const GLubyte *)"GL_EXT_disjoint_timer_query";
}
static void RUNE_GL_CALL getInteger(GLenum query, GLint *value) {
    switch (query) {
    case GL_MAJOR_VERSION: *value = 3; break;
    case GL_MINOR_VERSION: *value = 0; break;
    case 0x821d: *value = 1; break; // GL_NUM_EXTENSIONS
    case 0x8fbb: *value = disjoint; disjoint = 0; break;
    default: assert(0);
    }
}
static void RUNE_GL_CALL generate(GLsizei count, GLuint *ids) {
    for (int i = 0; i < count; ++i) {
        assert(nextQuery < sizeof(samples) / sizeof(*samples));
        ids[i] = nextQuery++;
        ++liveQueries;
    }
}
static void RUNE_GL_CALL release(GLsizei count, const GLuint *ids) {
    for (int i = 0; i < count; ++i) {
        assert(ids[i] && liveQueries && ids[i] != (GLuint)active);
        --liveQueries;
    }
}
static void RUNE_GL_CALL queryInfo(GLenum target, GLenum query, GLint *value) {
    if (query == 0x8865) *value = active;
    else *value = target == 0x8e28 && elapsedOnly ? 0 : 64;
}
static void RUNE_GL_CALL counter(GLuint id, GLenum target) {
    assert(target == 0x8e28);
    samples[id] = tick;
}
static void RUNE_GL_CALL begin(GLenum target, GLuint id) {
    assert(target == 0x88bf && !active);
    active = (GLint)id;
    samples[id] = tick;
}
static void RUNE_GL_CALL end(GLenum target) {
    assert(target == 0x88bf && active);
    samples[active] = tick - samples[active];
    active = 0;
}
static void RUNE_GL_CALL available(GLuint id, GLenum query, GLuint *value) {
    assert(id && query == 0x8867);
    *value = 1;
}
static void RUNE_GL_CALL result(GLuint id, GLenum query, uint64_t *value) {
    assert(query == 0x8866);
    *value = samples[id];
}
static void *resolve(const char *name) {
#define MAP(gl, fn) if (strcmp(name, gl) == 0) return (void *)fn
    MAP("glGetString", getString);
    MAP("glGetStringi", getStringi);
    MAP("glGetIntegerv", getInteger);
    MAP("glGenQueriesEXT", generate);
    MAP("glDeleteQueriesEXT", release);
    MAP("glGetQueryivEXT", queryInfo);
    MAP("glQueryCounterEXT", counter);
    MAP("glBeginQueryEXT", begin);
    MAP("glEndQueryEXT", end);
    MAP("glGetQueryObjectuivEXT", available);
    MAP("glGetQueryObjectui64vEXT", result);
#undef MAP
    return NULL;
}

static void frame(RuneGLTimer *timer, uint64_t start, uint64_t stop) {
    tick = start;
    assert(rune_gl_timer_begin(timer));
    tick = stop;
    assert(rune_gl_timer_mark(timer, 0));
    rune_gl_timer_end(timer);
}

static void check(GLint elapsed) {
    elapsedOnly = elapsed;
    uint64_t first = 0, last = 0;
    RuneGLTimer *timer = rune_gl_frame_timer_open(resolve);
    assert(timer && !rune_gl_timer_read_ticks(timer, &first, &last));
    frame(timer, 12, 20);
    frame(timer, 20, 37);
    disjoint = 1;
    assert(!rune_gl_timer_read_ticks(timer, &first, &last));
    assert(!rune_gl_timer_read_ticks(timer, &first, &last));
    rune_gl_timer_close(timer);
    assert(!liveQueries && !active);

    timer = rune_gl_frame_timer_open(resolve);
    assert(timer);
    assert(rune_gl_timer_begin(timer));
    rune_gl_timer_cancel(timer);
    assert(!active);
    frame(timer, 1000, 2500);
    assert(rune_gl_timer_read_ticks(timer, &first, &last));
    assert(first == (elapsed ? 0 : 1000) && last - first == 1500);
    assert(!rune_gl_timer_read_ticks(timer, &first, &last));

    // The original nonblocking live API still resolves interval durations.
    RuneGLTimerInterval interval;
    frame(timer, 5000, 1005000);
    assert(rune_gl_timer_read(timer, 0, &interval, 1) == 1);
    assert(interval.milliseconds == 1);
    rune_gl_timer_close(timer);
    assert(!liveQueries && !active);
}

int main(void) {
    check(0);
    check(1);
    return 0;
}
