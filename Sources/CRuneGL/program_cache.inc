// Program binaries are optional even on GLES 3. A driver rejection falls
// through to the original source linker on the same draw.
#if defined(__ANDROID__) || defined(__linux__) || defined(_WIN32)
#include <stdatomic.h>
#ifndef _WIN32
#include <pthread.h>
#endif

enum {
    cache_num_formats = 0x87FE,
    cache_formats = 0x87FF,
    cache_binary_length = 0x8741,
    cache_retrievable_hint = 0x8257,
    cache_max_bytes = 16 * 1024 * 1024,
    cache_max_formats = 64
};

typedef struct {
#ifndef _WIN32
    void (*ProgramBinary)(GLuint, GLenum, const void *, GLsizei);
    void (*GetProgramBinary)(GLuint, GLsizei, GLsizei *, GLenum *, void *);
    void (*ProgramParameteri)(GLuint, GLenum, GLint);
#endif
    RuneGLCacheBegin begin;
    RuneGLCacheFinish finish;
} RuneProgramCacheAPI;

typedef struct {
    void *token;
    int invalid;
} RuneProgramCacheAttempt;

// Published once, before the first native warm-up. Separate GL contexts
// are free to load and save the same key concurrently.
static RuneProgramCacheAPI program_cache;
static atomic_bool program_cache_ready;
#ifdef _WIN32
static atomic_flag program_cache_lock = ATOMIC_FLAG_INIT;
#define CACHE_DRIVER(gl, name) ((gl)->name)
#else
static pthread_mutex_t program_cache_lock = PTHREAD_MUTEX_INITIALIZER;
#define CACHE_DRIVER(gl, name) (program_cache.name)
#endif

int32_t rune_gl_install_program_cache(RuneGLResolve resolve, RuneGLCacheBegin begin, RuneGLCacheFinish finish) {
    if (!resolve || !begin || !finish) return 0;
#ifdef _WIN32
    // Publish the two callbacks only. Never share driver entry points
    // between a prewarm worker and a later context on a different adapter.
    while (atomic_flag_test_and_set_explicit(&program_cache_lock, memory_order_acquire)) {}
    if (!atomic_load_explicit(&program_cache_ready, memory_order_relaxed)) {
        program_cache = (RuneProgramCacheAPI){ .begin = begin, .finish = finish };
        atomic_store_explicit(&program_cache_ready, 1, memory_order_release);
    }
    atomic_flag_clear_explicit(&program_cache_lock, memory_order_release);
    return 1;
#else
    pthread_mutex_lock(&program_cache_lock);
    if (!atomic_load_explicit(&program_cache_ready, memory_order_relaxed)) {
        RuneProgramCacheAPI api = { .begin = begin, .finish = finish };
        api.ProgramBinary = resolve("glProgramBinary");
        api.GetProgramBinary = resolve("glGetProgramBinary");
        api.ProgramParameteri = resolve("glProgramParameteri");
        if (api.ProgramBinary && api.GetProgramBinary && api.ProgramParameteri) {
            program_cache = api;
            atomic_store_explicit(&program_cache_ready, 1, memory_order_release);
        }
    }
    int ready = atomic_load_explicit(&program_cache_ready, memory_order_relaxed);
    pthread_mutex_unlock(&program_cache_lock);
    return ready;
#endif
}

static void program_cache_mark(const RuneGLAPI *gl, const RuneProgramCacheAttempt *attempt, GLuint program) {
    (void)gl;
    if (attempt->token) CACHE_DRIVER(gl, ProgramParameteri)(program, cache_retrievable_hint, 1);
}

static GLuint program_cache_begin(const RuneGLAPI *gl, RuneProgramCacheAttempt *attempt,
                                  int es, int variant, const char *prefix, const char *defines,
                                  const char *vs, const char *fs_prefix, const char *fs) {
    if (!atomic_load_explicit(&program_cache_ready, memory_order_acquire)) return 0;
#ifdef _WIN32
    if (!gl->ProgramBinary || !gl->GetProgramBinary || !gl->ProgramParameteri) return 0;
#endif
    if (!es) {
        GLint major = 0, minor = 0;
        gl->GetIntegerv(GL_MAJOR_VERSION, &major);
        gl->GetIntegerv(GL_MINOR_VERSION, &minor);
        if (major < 4 || (major == 4 && minor < 1)) return 0;
    }
    GLint count = 0;
    gl->GetIntegerv(cache_num_formats, &count);
    if (count <= 0 || count > cache_max_formats) return 0;
    const RuneGLProgramKey key = {
        (const char *)gl->GetString(GL_VENDOR), (const char *)gl->GetString(GL_RENDERER),
        (const char *)gl->GetString(GL_VERSION), es, variant, prefix, defines, vs, fs_prefix, fs
    };
    if (!key.vendor || !key.renderer || !key.version) return 0;
    RuneGLProgramBinary binary = {0};
    attempt->token = program_cache.begin(&key, &binary);
    if (!binary.bytes) return 0;

    GLuint program = 0;
    if (attempt->token && binary.length > 0 && binary.length <= cache_max_bytes) {
        GLint formats[cache_max_formats] = {0};
        gl->GetIntegerv(cache_formats, formats);
        for (int i = 0; i < count; ++i) {
            if ((GLenum)formats[i] != binary.format) continue;
            program = gl->CreateProgram();
            if (program) {
                GLint linked = 0;
                CACHE_DRIVER(gl, ProgramBinary)(program, binary.format, binary.bytes, binary.length);
                gl->GetProgramiv(program, GL_LINK_STATUS, &linked);
                if (!linked) {
                    gl->DeleteProgram(program);
                    program = 0;
                    // Drivers can signal a stale binary with a GL error as
                    // well as a false link status. The fresh compile follows.
                    (void)gl->GetError();
                }
            }
            break;
        }
    }
    free(binary.bytes);
    if (program) {
        program_cache.finish(attempt->token, NULL, 0);
        attempt->token = NULL;
    } else {
        attempt->invalid = 1;
    }
    return program;
}

static void program_cache_finish(const RuneGLAPI *gl, RuneProgramCacheAttempt *attempt, GLuint program) {
    if (!attempt->token) return;
    GLint length = 0;
    if (program) gl->GetProgramiv(program, cache_binary_length, &length);
    RuneGLProgramBinary binary = {0};
    if (length > 0 && length <= cache_max_bytes) {
        binary.bytes = malloc((size_t)length);
        if (binary.bytes) {
            CACHE_DRIVER(gl, GetProgramBinary)(program, length, &binary.length, &binary.format, binary.bytes);
            if (binary.length <= 0 || binary.length > length) {
                (void)gl->GetError();
                binary.length = 0;
            }
        }
    }
    program_cache.finish(attempt->token, binary.length > 0 ? &binary : NULL, attempt->invalid);
    free(binary.bytes);
    attempt->token = NULL;
}
#undef CACHE_DRIVER
#else
// Other backends use their existing compiler or binary archive path.
typedef struct { int unused; } RuneProgramCacheAttempt;
#define program_cache_begin(gl, attempt, ...) ((void)(attempt), 0u)
#define program_cache_mark(gl, attempt, program) ((void)(attempt))
#define program_cache_finish(gl, attempt, program) ((void)(attempt))
#endif
