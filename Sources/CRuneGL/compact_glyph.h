#ifndef RUNE_GL_COMPACT_GLYPH_H
#define RUNE_GL_COMPACT_GLYPH_H

#include "gl_api.h"

typedef struct {
    uint32_t first, end, vertex, block, page;
} RuneGLCompactRun;

typedef struct {
    GLuint program;
    GLint viewport, origin, srgb, layer, fade_stops;
} RuneGLCompactProgram;

#define RUNE_COMPACT_LCD 0x80000000u
#define RUNE_COMPACT_BLOCK 0x7fffffffu

typedef struct {
    RuneGLCompactProgram gray, lcd;
    GLuint vao, vertices, styles;
    size_t vertex_capacity, style_capacity;
    RuneGLCompactInput input;
} RuneGLCompact;

int rune_compact_adopt(const RuneGLAPI *, RuneGLCompact *, int lcd, GLuint program,
                       char *error, size_t capacity);
void rune_compact_destroy(const RuneGLAPI *, RuneGLCompact *);
void rune_compact_free_buffers(const RuneGLAPI *, RuneGLCompact *);
int rune_compact_set(RuneGLCompact *, const RuneGLCompactInput *);
void rune_compact_upload(const RuneGLAPI *, RuneGLCompact *);
void rune_compact_write_wide(const RuneGLAPI *, const RuneGLCompact *, const void *instances,
                            size_t first, size_t length);
size_t rune_compact_first(const RuneGLCompact *, size_t start);
void rune_compact_draw(const RuneGLAPI *, const RuneGLCompact *, const RuneGLCompactRun *,
                      size_t first, size_t end, int width, int height, int x, int y, int srgb, int layer,
                      const float fade_stops[2]);
#endif
