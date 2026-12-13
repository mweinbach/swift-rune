#ifndef RUNE_GL_SURFACE_H
#define RUNE_GL_SURFACE_H

#include "gl_api.h"
#include "include/CRuneGLSurface.h"

typedef struct RuneGLSurfaces RuneGLSurfaces;
const RuneGLAPI *rune_gl_plane_api(RuneGLPlaneContext *context);
int rune_gl_sync_wait(const RuneGLAPI *gl, void *fence, int wait);
RuneGLSurfaces *rune_surfaces_create(const RuneGLAPI *gl, int es, const char *vs,
                                     const char *fs, char *error, size_t capacity);
void rune_surfaces_trim_slot(RuneGLSurfaces *s, uint64_t key, uint64_t version);
int rune_surfaces_upload_regions(RuneGLSurfaces *s, uint64_t key, uint64_t version, int width, int height,
                            int format, const uint8_t *plane0, size_t bytes0, const uint8_t *plane1,
                            size_t bytes1, RuneGLSurfaceUpdate update, char *error, size_t capacity);
int rune_surfaces_upload(RuneGLSurfaces *s, uint64_t key, uint64_t version, int width,
                         int height, int format, const uint8_t *plane0, size_t bytes0,
                         const uint8_t *plane1, size_t bytes1, RuneGLSurfaceCopy copy, RuneGLPlaneCopy copy_planes, void *source,
                         char *error, size_t capacity);
#if defined(__linux__)
typedef struct RuneGLAHBBlit RuneGLAHBBlit;
#if defined(__ANDROID__)
void rune_gl_ahb_blit_destroy(const RuneGLAPI *gl, RuneGLAHBBlit *blit);
int rune_gl_ahb_blit(const RuneGLAPI *gl, RuneGLAHBBlit **blit, void *image, GLuint texture,
                      int width, int height, const RuneGLExternalImage *source);
#endif
int rune_gl_external_textures(const RuneGLAPI *gl, int width, int height, int format,
                              const RuneGLExternalImage *source, const GLuint textures[2], RuneGLAHBBlit **blit);
int rune_surfaces_import_external(RuneGLSurfaces *s, uint64_t key, uint64_t version, int width,
                                  int height, int format, const RuneGLExternalImage *source);
#endif
void rune_surfaces_resources(const RuneGLSurfaces *s, RuneGLResources *usage);
int rune_surfaces_draw(RuneGLSurfaces *s, int width, int height, int origin_x, int origin_y, int additive,
                       const RuneGLSurfaceDraw *draw, char *error, size_t capacity);
void rune_surfaces_prune(RuneGLSurfaces *s, const RuneGLSurfaceDraw *draws, size_t count);
void rune_surfaces_destroy(RuneGLSurfaces *s);

#endif
