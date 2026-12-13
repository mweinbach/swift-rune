#ifndef RUNE_GL_IMAGE_WRITER_H
#define RUNE_GL_IMAGE_WRITER_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneGL RuneGL;
typedef struct RuneGLImageWriter RuneGLImageWriter;
typedef struct { uint32_t texture, linear; } RuneGLImageView;

/* Captured on the rendering thread. A secondary writer owns a shared GL
 * context, entered lazily by a single worker and released before publication.
 * The owner and each worker have independent bindings and pixel-store state. */
RuneGLImageWriter *rune_gl_image_writer_create(const RuneGL *renderer, int secondary);
void rune_gl_image_writer_destroy(RuneGLImageWriter *writer);
int rune_gl_image_writer_enter(RuneGLImageWriter *writer);
int rune_gl_image_writer_leave(RuneGLImageWriter *writer);
/* 1: BC7, 2: LDR ASTC. A format enum of 0 always selects uncompressed RGBA. */
uint32_t rune_gl_image_compression(const RuneGLImageWriter *writer);
uint32_t rune_gl_image_write(RuneGLImageWriter *writer, uint32_t texture,
                             uint32_t format, int srgb, int width, int height,
                             int first_row, int rows, const uint8_t *bytes, size_t count);
/* Aligned, disjoint mip tile. The texture already exists in the shared context. */
int rune_gl_image_write_region(RuneGLImageWriter *writer, uint32_t texture, uint32_t format,
                               int page_w, int page_h, int x, int y, int width, int height,
                               const uint8_t *bytes, size_t count);
void rune_gl_image_delete(RuneGLImageWriter *writer, const uint32_t *textures, size_t count);

/* Payload is borrowed until the paired reset. The Swift renderer owns each
 * texture and keeps its exact handles alive while a retained pose is armed. */
void rune_gl_frame_image_views(RuneGL *renderer, const RuneGLImageView *views, size_t count);

#ifdef __cplusplus
}
#endif
#endif
