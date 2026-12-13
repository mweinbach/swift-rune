#ifndef RUNE_PRODUCTION_BLUR_H
#define RUNE_PRODUCTION_BLUR_H

#include "gl_api.h"

typedef struct RuneGLBlur RuneGLBlur;
RuneGLBlur *rune_gl_blur_create(const RuneGLAPI *gl, int es, const char *fullscreen,
                                const char *fragment, char *error, size_t capacity);
void rune_gl_blur_destroy(RuneGLBlur *blur);
void rune_gl_blur_resources(const RuneGLBlur *blur, RuneGLResources *usage);
int rune_gl_layer_blur_passes(const RuneGLBlur *blur);
RuneGLLayerBlurStats rune_gl_blur_stats(const RuneGLBlur *blur);
uint64_t rune_gl_blur_bytes(const RuneGLBlur *blur);
void rune_gl_blur_rest(RuneGLBlur *blur);
void rune_gl_blur_drop_pyramid(RuneGLBlur *blur);
void rune_gl_blur_drop_scratch(RuneGLBlur *blur);
uint64_t rune_gl_blur_epoch(const RuneGLBlur *blur);
int rune_gl_blur_batch(RuneGLBlur *blur, GLenum format, int width, int height, GLuint source,
                       const float *rect, const RuneGLBackdrop *group, size_t count, size_t member,
                       int generate, RuneGLBackdropStats *stats, GLuint *result,
                       char *error, size_t capacity);

/* rect is the planned layer allocation rect or the backdrop element rect, in
 * top-left device pixels. The result is a viewport-sized premultiplied texture
 * valid until the next blur call. The caller rebinds its own draw state. */
int rune_gl_blur_draw(RuneGLBlur *blur, GLenum format, int width, int height,
                      GLuint source, GLuint layer_fbo, const float *rect, float sigma, int backdrop,
                      int additive, GLuint *result, char *error, size_t capacity);

#endif
