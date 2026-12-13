#if defined(__linux__)
#include "gl_surface.h"

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define RUNE_DRM_CODE(a,b,c,d) ((uint32_t)(a) | ((uint32_t)(b) << 8) | ((uint32_t)(c) << 16) | ((uint32_t)(d) << 24))
#define RUNE_DRM_INVALID UINT64_C(0x00ffffffffffffff)
#define RUNE_DRM_R8 RUNE_DRM_CODE('R','8',' ',' ')
#define RUNE_DRM_GR88 RUNE_DRM_CODE('G','R','8','8')
#define RUNE_DRM_AB24 RUNE_DRM_CODE('A','B','2','4')
#define RUNE_DRM_NV12 RUNE_DRM_CODE('N','V','1','2')
#define RUNE_DRM_P010 RUNE_DRM_CODE('P','0','1','0')
#define RUNE_GL_SWIZZLE_A 0x8E45

typedef void (*BindImage)(GLenum target, void *image);

static int has_extension(const char *list, const char *name) {
    if (!list) return 0;
    const size_t length = strlen(name);
    for (const char *p = list; (p = strstr(p, name)); p += length)
        if ((p == list || p[-1] == ' ') && (!p[length] || p[length] == ' ')) return 1;
    return 0;
}

static const char *current_extensions(EGLDisplay dpy) {
    if (dpy == EGL_NO_DISPLAY || eglGetCurrentContext() == EGL_NO_CONTEXT) return NULL;
    return eglQueryString(dpy, EGL_EXTENSIONS);
}

void rune_gl_surface_finish_borrowed(RuneGL *renderer) {
    const RuneGLAPI *gl = rune_gl_current_api(renderer);
    if (gl) gl->Finish();
}

int rune_gl_dmabuf_render_node(char *path, size_t capacity) {
    if (!path || !capacity) return 0;
    *path = 0;
    EGLDisplay dpy = eglGetCurrentDisplay();
    if (!has_extension(current_extensions(dpy), "EGL_EXT_image_dma_buf_import")) return 0;
#if defined(EGL_DRM_RENDER_NODE_FILE_EXT)
    PFNEGLQUERYDISPLAYATTRIBEXTPROC query = (PFNEGLQUERYDISPLAYATTRIBEXTPROC)eglGetProcAddress("eglQueryDisplayAttribEXT");
    PFNEGLQUERYDEVICESTRINGEXTPROC string = (PFNEGLQUERYDEVICESTRINGEXTPROC)eglGetProcAddress("eglQueryDeviceStringEXT");
    EGLAttrib device = 0;
    if (query && string && query(dpy, EGL_DEVICE_EXT, &device) && device) {
        const char *name = string((EGLDeviceEXT)device, EGL_DRM_RENDER_NODE_FILE_EXT);
        if (name && strlen(name) < capacity) snprintf(path, capacity, "%s", name);
    }
#endif
    return 1;
}

/* Ask for 2D-sampleable modifiers on the active device. Multi-plane imports
 * additionally check support for each byte plane in the Swift caller. */
int rune_gl_dmabuf_modifiers(uint32_t fourcc, uint64_t *modifiers, int capacity) {
    EGLDisplay dpy = eglGetCurrentDisplay();
    if (!modifiers || capacity < 1 || capacity > 4096 ||
        !has_extension(current_extensions(dpy), "EGL_EXT_image_dma_buf_import_modifiers")) return 0;
    PFNEGLQUERYDMABUFMODIFIERSEXTPROC query = (PFNEGLQUERYDMABUFMODIFIERSEXTPROC)eglGetProcAddress("eglQueryDmaBufModifiersEXT");
    if (!query) return 0;
    EGLBoolean *external = calloc((size_t)capacity, sizeof(*external));
    EGLuint64KHR *values = calloc((size_t)capacity, sizeof(*values));
    EGLint count = 0;
    int n = 0;
    if (external && values && query(dpy, (EGLint)fourcc, capacity, values, external, &count)) {
        for (int i = 0; i < count && i < capacity; ++i) {
            if (values[i] == RUNE_DRM_INVALID) continue;
            if (external[i] && fourcc != RUNE_DRM_NV12 && fourcc != RUNE_DRM_P010) continue;
            int found = 0;
            for (int j = 0; j < n; ++j) found |= modifiers[j] == values[i];
            if (!found) modifiers[n++] = values[i];
        }
    }
    free(values);
    free(external);
    return n;
}

/* eglCreateSyncKHR consumes its own copy of the fd. Keep the producer's
 * descriptor for other devices, software readers and the deferred waiter. */
static int acquire(EGLDisplay dpy, const char *extensions, int fd) {
    if (fd < 0) return 1;
    if (!has_extension(extensions, "EGL_ANDROID_native_fence_sync") ||
        !has_extension(extensions, "EGL_KHR_wait_sync")) return 0;
    PFNEGLCREATESYNCKHRPROC create = (PFNEGLCREATESYNCKHRPROC)eglGetProcAddress("eglCreateSyncKHR");
    PFNEGLWAITSYNCKHRPROC wait = (PFNEGLWAITSYNCKHRPROC)eglGetProcAddress("eglWaitSyncKHR");
    PFNEGLDESTROYSYNCKHRPROC destroy = (PFNEGLDESTROYSYNCKHRPROC)eglGetProcAddress("eglDestroySyncKHR");
    if (!create || !wait || !destroy) return 0;
    int copy = fcntl(fd, F_DUPFD_CLOEXEC, 0);
    if (copy < 0) return 0;
    const EGLint attrs[] = { EGL_SYNC_NATIVE_FENCE_FD_ANDROID, copy, EGL_NONE };
    EGLSyncKHR sync = create(dpy, EGL_SYNC_NATIVE_FENCE_ANDROID, attrs);
    if (sync == EGL_NO_SYNC_KHR) return 0;
    int result = wait(dpy, sync, 0) == EGL_TRUE;
    destroy(dpy, sync);
    return result;
}

static EGLImageKHR import_drm(PFNEGLCREATEIMAGEKHRPROC create, EGLDisplay dpy, int modifiers,
                              uint32_t fourcc, int w, int h, const RuneDmaBufPlane *planes, int count) {
    if (!planes || count < 1 || count > 4) return EGL_NO_IMAGE_KHR;
    EGLint attrs[48] = {
        EGL_WIDTH, w, EGL_HEIGHT, h, EGL_LINUX_DRM_FOURCC_EXT, (EGLint)fourcc
    };
    int next = 6;
    for (int i = 0; i < count; ++i) {
        const RuneDmaBufPlane *p = &planes[i];
        if (p->fd < 0 || p->stride == 0 || p->stride > INT_MAX || p->offset > INT_MAX ||
            p->modifier == RUNE_DRM_INVALID || (!modifiers && (p->modifier != 0 || i == 3))) return EGL_NO_IMAGE_KHR;
        const EGLint fd = i == 3 ? EGL_DMA_BUF_PLANE3_FD_EXT : EGL_DMA_BUF_PLANE0_FD_EXT + i * 3;
        attrs[next++] = fd;
        attrs[next++] = p->fd;
        attrs[next++] = fd + 1;
        attrs[next++] = (EGLint)p->offset;
        attrs[next++] = fd + 2;
        attrs[next++] = (EGLint)p->stride;
        if (modifiers) {
            attrs[next++] = EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT + i * 2;
            attrs[next++] = (EGLint)p->modifier;
            attrs[next++] = EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT + i * 2;
            attrs[next++] = (EGLint)(p->modifier >> 32);
        }
    }
    attrs[next] = EGL_NONE;
    return create(dpy, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, NULL, attrs);
}

struct RuneGLExternalStorage {
    EGLDisplay display;
    EGLImageKHR images[2];
    PFNEGLDESTROYIMAGEKHRPROC destroy;
    int count, width, height, format;
};

void rune_gl_external_close(RuneGLExternalStorage *storage) {
    if (!storage) return;
    for (int i = 0; i < storage->count; ++i)
        storage->destroy(storage->display, storage->images[i]);
    free(storage);
}

RuneGLExternalStorage *rune_gl_external_open(int width, int height, int format, const RuneGLExternalImage *source) {
    if (!source || width <= 0 || width > 16384 || height <= 0 || height > 16384 || source->count > 4) return NULL;
    EGLDisplay dpy = eglGetCurrentDisplay();
    const char *extensions = current_extensions(dpy);
    if (!extensions) return 0;
    PFNEGLCREATEIMAGEKHRPROC create = (PFNEGLCREATEIMAGEKHRPROC)eglGetProcAddress("eglCreateImageKHR");
    PFNEGLDESTROYIMAGEKHRPROC destroy = (PFNEGLDESTROYIMAGEKHRPROC)eglGetProcAddress("eglDestroyImageKHR");
    if (!create || !destroy) return NULL;
    EGLImageKHR images[2] = { EGL_NO_IMAGE_KHR, EGL_NO_IMAGE_KHR };
    int count = 1;
    if (source->hardware_buffer) {
#if defined(__ANDROID__)
        if (!has_extension(extensions, "EGL_ANDROID_image_native_buffer")) return 0;
        PFNEGLGETNATIVECLIENTBUFFERANDROIDPROC client =
            (PFNEGLGETNATIVECLIENTBUFFERANDROIDPROC)eglGetProcAddress("eglGetNativeClientBufferANDROID");
        if (!client) return 0;
        EGLClientBuffer buffer = client(source->hardware_buffer);
        if (!buffer) return 0;
        images[0] = create(dpy, EGL_NO_CONTEXT, EGL_NATIVE_BUFFER_ANDROID, buffer, NULL);
#else
        return 0;
#endif
    } else {
        if (!has_extension(extensions, "EGL_EXT_image_dma_buf_import")) return 0;
        int modifiers = has_extension(extensions, "EGL_EXT_image_dma_buf_import_modifiers");
        if (source->fourcc == RUNE_DRM_NV12 || source->fourcc == RUNE_DRM_P010) {
            if (source->count != 2 || !source->planes) return 0;
            const int p010 = source->fourcc == RUNE_DRM_P010;
            if (p010 ? (format != 5 && format != 6) : (format != 1 && format != 2)) return 0;
            /* Import the raw bytes as the same plane formats used by the
             * software upload path. Avoid implicit driver YUV conversion. */
            count = 2;
            images[0] = import_drm(create, dpy, modifiers, p010 ? RUNE_DRM_GR88 : RUNE_DRM_R8,
                                   width, height, source->planes, 1);
            images[1] = import_drm(create, dpy, modifiers, p010 ? RUNE_DRM_AB24 : RUNE_DRM_GR88,
                                   width / 2, height / 2, source->planes + 1, 1);
        } else {
            images[0] = import_drm(create, dpy, modifiers, source->fourcc,
                                   width, height, source->planes, (int)source->count);
        }
    }
    if (images[0] != EGL_NO_IMAGE_KHR && (count == 1 || images[1] != EGL_NO_IMAGE_KHR)) {
        RuneGLExternalStorage *result = malloc(sizeof(*result));
        if (result) {
            *result = (RuneGLExternalStorage){ dpy, {images[0], images[1]}, destroy, count, width, height, format };
            return result;
        }
    }
    for (int i = 0; i < count; ++i)
        if (images[i] != EGL_NO_IMAGE_KHR) destroy(dpy, images[i]);
    return NULL;
}

int rune_gl_external_textures(const RuneGLAPI *gl, int width, int height, int format,
                              const RuneGLExternalImage *source, const GLuint textures[2], RuneGLAHBBlit **blit) {
    EGLDisplay dpy = eglGetCurrentDisplay();
    const char *extensions = current_extensions(dpy);
    BindImage bind = (BindImage)eglGetProcAddress("glEGLImageTargetTexture2DOES");
    if (!extensions || !bind) return 0;
    RuneGLExternalStorage *slot = source->cached;
    if (!slot) slot = rune_gl_external_open(width, height, format, source);
    if (!slot) return 0;
    int success = 0;
    if (slot->display != dpy || slot->width != width || slot->height != height || slot->format != format) goto cleanup;
    const EGLImageKHR *images = slot->images;
    const int count = slot->count;
    (void)blit;
#if defined(__ANDROID__)
    if (source->hardware_buffer) {
        /* Known RGB allocations are ordinary 2D images. MediaCodec and
         * vendor formats use an external sampler and a private RGB target. */
        const uint32_t kind = source->hardware_format;
        if (kind != 1 && kind != 2 && kind != 0x16 && kind != 0x2b) {
            if (images[0] != EGL_NO_IMAGE_KHR && acquire(dpy, extensions, source->acquire_fd))
                success = rune_gl_ahb_blit(gl, blit, images[0], textures[0], width, height, source);
            goto cleanup;
        }
    }
#endif
    for (int i = 0; i < count; ++i) {
        if (images[i] == EGL_NO_IMAGE_KHR) goto cleanup;
        gl->BindTexture(GL_TEXTURE_2D, textures[i]);
        bind(GL_TEXTURE_2D, images[i]);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        if ((source->fourcc & 0xff) == 'X')
            gl->TexParameteri(GL_TEXTURE_2D, RUNE_GL_SWIZZLE_A, GL_ONE);
        if (gl->GetError() != GL_NO_ERROR) goto cleanup;
    }
    success = acquire(dpy, extensions, source->acquire_fd);
cleanup:
    if (!source->cached) rune_gl_external_close(slot);
    return success;
}
#endif
