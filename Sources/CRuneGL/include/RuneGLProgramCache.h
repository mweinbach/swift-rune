#ifndef RUNE_GL_PROGRAM_CACHE_H
#define RUNE_GL_PROGRAM_CACHE_H
#include <stdint.h>

#if defined(__ANDROID__) || defined(__linux__) || defined(_WIN32)
// The exact sources passed to glShaderSource, including the version,
// precision, vertex mode and fragment extension preambles.
typedef struct {
    const char *vendor, *renderer, *version;
    int32_t es, variant;
    const char *vertex_prefix, *vertex_defines, *vertex;
    const char *fragment_prefix, *fragment;
} RuneGLProgramKey;

typedef struct {
    uint32_t format;
    int32_t length;
    uint8_t *bytes;
} RuneGLProgramBinary;

// begin returns an opaque token if the program is cacheable. Optional
// binary payloads returned by begin are freed by the GL host. finish runs
// exactly once per token. A non-null payload is a fresh driver binary
// borrowed until finish returns, and invalid marks an unusable prior entry.
typedef void *(*RuneGLCacheBegin)(const RuneGLProgramKey *key, RuneGLProgramBinary *binary);
typedef void (*RuneGLCacheFinish)(void *token, const RuneGLProgramBinary *binary, int32_t invalid);
int32_t rune_gl_install_program_cache(RuneGLResolve resolve, RuneGLCacheBegin begin, RuneGLCacheFinish finish);
#if defined(_WIN32)
// Reader pins one regular, non-reparse file through length and data checks.
// Publication is exclusive-create followed by same-directory replacement.
uint8_t *rune_gl_cache_read(const uint16_t *path, uint32_t limit, uint32_t *length);
void rune_gl_cache_free(uint8_t *data);
int rune_gl_cache_publish(const uint16_t *temporary, const uint16_t *target,
                          const uint8_t *bytes, uint32_t length);
void rune_gl_cache_remove(const uint16_t *path);
#endif
#endif
#endif
