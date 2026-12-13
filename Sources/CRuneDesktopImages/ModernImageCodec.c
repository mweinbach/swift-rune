#if defined(__linux__) || defined(_WIN32)
#include "CRuneDesktopImages.h"
#include <stdlib.h>
#include <string.h>

/* The optional system decoders keep the default build usable without separate
 * development packages. Only load known ABI versions, and use caller-owned
 * memory for the exact, preflighted RGBA output. */
#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
typedef HMODULE Library;
static Library load(const char *name) {
    return LoadLibraryExA(name, NULL,
        LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
}
#define lookup(library, name) ((void *)GetProcAddress(library, name))
#define unload(library) FreeLibrary(library)
#else
#include <dlfcn.h>
typedef void *Library;
#define load(name) dlopen(name, RTLD_NOW | RTLD_LOCAL)
#define lookup(library, name) dlsym(library, name)
#define unload(library) dlclose(library)
#endif

#define BIND(result, name, parameters) \
    result (*name) parameters = (result (*) parameters)lookup(lib, #name); \
    if (!name) return -1

/* Public libavif 1.x decoder options prefix and RGB buffer ABI. The library
 * allocates its own decoder and image objects, including later extensions. */
typedef struct {
    int codec, threads, source, progressive, incremental, ignoreExif, ignoreXMP;
    uint32_t pixels, side, frames;
} AvifOptions;
typedef struct {
    uint32_t width, height, depth;
    int format, upsample, downsample, avoidLibYUV, ignoreAlpha, premultiplied, isFloat, threads;
    uint8_t *data;
    uint32_t stride;
} AvifRGB;

static int decode_avif(Library lib, const uint8_t *bytes, size_t length,
                       uint32_t width, uint32_t height, uint8_t *rgba) {
    BIND(const char *, avifVersion, (void));
    if (strncmp(avifVersion(), "1.", 2)) return -1;
    BIND(AvifOptions *, avifDecoderCreate, (void));
    BIND(void, avifDecoderDestroy, (AvifOptions *));
    BIND(void *, avifImageCreateEmpty, (void));
    BIND(void, avifImageDestroy, (void *));
    BIND(int, avifDecoderReadMemory, (AvifOptions *, void *, const uint8_t *, size_t));
    BIND(void, avifRGBImageSetDefaults, (AvifRGB *, const void *));
    BIND(int, avifImageYUVToRGB, (const void *, AvifRGB *));
    if (!bytes) return 1;
    if ((uint64_t)width * height > UINT32_MAX || width > UINT32_MAX / 4) return 0;

    AvifOptions *decoder = avifDecoderCreate();
    if (!decoder) return 0;
    decoder->threads = 1;
    decoder->ignoreXMP = decoder->ignoreExif = 1;
    decoder->pixels = width * height;
    decoder->side = width > height ? width : height;
    decoder->frames = 1;
    int success = 0;
    void *image = avifImageCreateEmpty();
    if (image && !avifDecoderReadMemory(decoder, image, bytes, length)) {
        AvifRGB rgb;
        avifRGBImageSetDefaults(&rgb, image);
        if (rgb.width == width && rgb.height == height) {
            rgb.depth = 8;
            rgb.format = 1; /* AVIF_RGB_FORMAT_RGBA */
            rgb.premultiplied = rgb.ignoreAlpha = rgb.isFloat = 0;
            rgb.threads = rgb.avoidLibYUV = 1;
            rgb.data = rgba;
            rgb.stride = width * 4;
            success = !avifImageYUVToRGB(image, &rgb);
        }
    }
    if (image) avifImageDestroy(image);
    avifDecoderDestroy(decoder);
    return success;
}

/* libjxl 0.10 and 0.11 use a versioned descriptor with reserved trailing
 * fields. We need the dimensions after orientation and the channel count. */
typedef struct {
    int container;
    uint32_t width, height, bits, exponentBits;
    float intensity, minNits;
    int relative;
    float linearBelow;
    int original, preview, animation, orientation;
    uint32_t channels, extra, alphaBits, alphaExponent;
    int associatedAlpha;
    uint8_t tail[184];
} JxlInfo;
typedef struct { uint32_t channels; int dataType, endian; size_t alignment; } JxlFormat;
typedef struct {
    void *opaque;
    void *(*allocate)(void *, size_t);
    void (*release)(void *, void *);
} JxlMemory;

/* No parallel runner is registered, so allocation accounting is local to this
 * synchronous decoder. Preserve malloc alignment for all returned pointers. */
typedef union { max_align_t alignment; size_t count; } Allocation;
static void *jxl_allocate(void *context, size_t size) {
    size_t *remaining = context;
    if (size > *remaining || sizeof(Allocation) > *remaining - size) return NULL;
    size_t total = sizeof(Allocation) + size;
    Allocation *header = malloc(total);
    if (!header) return NULL;
    *remaining -= total;
    header->count = total;
    return header + 1;
}
static void jxl_release(void *context, void *pointer) {
    if (!pointer) return;
    Allocation *header = (Allocation *)pointer - 1;
    *(size_t *)context += header->count;
    free(header);
}

/* Original-profile codestreams can retain their native color space even when
 * the requested output is sRGB. In this case, use a float scanline callback
 * and the decoder's actual output profile. No second canvas is required. */
typedef void (*JxlRow)(void *, size_t, size_t, size_t, const void *);
typedef struct {
    int space, white;
    double whiteXY[2];
    int primaries;
    double primariesXY[6];
    int transfer;
    double gamma;
    int intent;
} JxlEncoding;
typedef struct {
    Library library;
    void *transform;
    void (*destroy)(void *);
    void (*convert)(void *, const void *, void *, uint32_t);
    uint8_t *rgba;
    size_t width, height, written;
    int associated, components;
} ColorRows;
enum {
    RGBA8 = (4 << 16) | (1 << 7) | (3 << 3) | 1,
    RGBA_FLOAT = (1 << 22) | (4 << 16) | (1 << 7) | (3 << 3) | 4,
    GRAY_ALPHA_FLOAT = (1 << 22) | (3 << 16) | (1 << 7) | (1 << 3) | 4,
    COPY_ALPHA = 0x04000000
};

static int open_transform(ColorRows *rows, int gray, const void *icc, size_t size) {
#if defined(_WIN32)
    Library lib = load("lcms2.dll");
    if (!lib) lib = load("liblcms2-2.dll");
#else
    Library lib = load("liblcms2.so.2");
    if (!lib) lib = load("liblcms2.so");
#endif
    if (!lib) return -1;
    rows->library = lib;
    BIND(void *, cmsOpenProfileFromMem, (const void *, uint32_t));
    BIND(void *, cmsCreate_sRGBProfile, (void));
    BIND(void *, cmsCreateTransform, (void *, uint32_t, void *, uint32_t, uint32_t, uint32_t));
    BIND(void, cmsDoTransform, (void *, const void *, void *, uint32_t));
    BIND(void, cmsDeleteTransform, (void *));
    BIND(int, cmsCloseProfile, (void *));
    void *source = cmsOpenProfileFromMem(icc, (uint32_t)size);
    if (!source) return 0;
    void *target = cmsCreate_sRGBProfile();
    if (target) {
        rows->transform = cmsCreateTransform(source, gray ? GRAY_ALPHA_FLOAT : RGBA_FLOAT,
                                             target, RGBA8, 1, COPY_ALPHA);
        rows->destroy = cmsDeleteTransform;
        rows->convert = cmsDoTransform;
        cmsCloseProfile(target);
    }
    cmsCloseProfile(source);
    return rows->transform != NULL;
}

static uint8_t quantize(float value) {
    if (!(value > 0)) return 0;
    return value >= 1 ? 255 : (uint8_t)(value * 255 + 0.5f);
}

static void output_colors(void *context, size_t x, size_t y, size_t count, const void *samples) {
    ColorRows *rows = context;
    if (!samples || y >= rows->height || x > rows->width || count > rows->width - x) return;
    uint8_t *output = rows->rgba + (y * rows->width + x) * 4;
    rows->written += count;
    if (!rows->associated) {
        rows->convert(rows->transform, samples, output, (uint32_t)count);
        return;
    }
    /* libjxl's integer unpremultiply path rounds some half-opacity colors
     * down. Divide before quantization, then clamp once at the RGBA8 edge. */
    const float *input = samples;
    const int n = rows->components;
    float scratch[256 * 4];
    while (count) {
        uint32_t batch = count < 256 ? (uint32_t)count : 256;
        for (uint32_t i = 0; i < batch; i++, input += n) {
            float alpha = input[n - 1];
            float *out = scratch + i * n;
            for (int c = 0; c < n - 1; c++) out[c] = alpha > 0 ? input[c] / alpha : 0;
            out[n - 1] = alpha;
            if (!rows->transform) {
                for (int c = 0; c < 3; c++) output[i * 4 + c] = quantize(out[n == 2 ? 0 : c]);
                output[i * 4 + 3] = quantize(alpha);
            }
        }
        if (rows->transform) rows->convert(rows->transform, scratch, output, batch);
        output += batch * 4;
        count -= batch;
    }
}

static int decode_jxl(Library lib, const uint8_t *bytes, size_t length,
                      uint32_t *width, uint32_t *height, size_t working,
                      uint8_t *rgba, size_t outputSize) {
    BIND(uint32_t, JxlDecoderVersion, (void));
    uint32_t version = JxlDecoderVersion();
    if (version < 10000 || version >= 12000) return -1;
    BIND(void *, JxlDecoderCreate, (const JxlMemory *));
    BIND(void, JxlDecoderDestroy, (void *));
    BIND(int, JxlDecoderSubscribeEvents, (void *, int));
    BIND(int, JxlDecoderSetInput, (void *, const uint8_t *, size_t));
    BIND(void, JxlDecoderCloseInput, (void *));
    BIND(int, JxlDecoderProcessInput, (void *));
    BIND(int, JxlDecoderGetBasicInfo, (const void *, JxlInfo *));
    BIND(int, JxlDecoderGetColorAsEncodedProfile, (const void *, int, JxlEncoding *));
    BIND(int, JxlDecoderGetICCProfileSize, (const void *, int, size_t *));
    BIND(int, JxlDecoderGetColorAsICCProfile, (const void *, int, uint8_t *, size_t));
    BIND(int, JxlDecoderSetImageOutCallback, (void *, const JxlFormat *, JxlRow, void *));
    BIND(int, JxlDecoderImageOutBufferSize, (const void *, const JxlFormat *, size_t *));
    BIND(int, JxlDecoderSetImageOutBuffer, (void *, const JxlFormat *, void *, size_t));
    if (!bytes) return 1;
    JxlMemory memory = {&working, jxl_allocate, jxl_release};
    void *decoder = JxlDecoderCreate(&memory);
    if (!decoder) return 0;
    enum { BASIC = 0x40, COLOR = 0x100, FULL = 0x1000, NEED_BUFFER = 5 };
    const JxlFormat format = {4, 2, 0, 0}; /* RGBA, uint8, native endian, packed */
    JxlInfo info = {0};
    int success = 0;
    ColorRows rows = {0};
    if (JxlDecoderSubscribeEvents(decoder, BASIC | COLOR | FULL) ||
        JxlDecoderSetInput(decoder, bytes, length)) goto done;
    JxlDecoderCloseInput(decoder);

    /* Stop at the first fully composited frame, including for animations.
     * The decoder applies orientation once, independent of EXIF boxes. */
    if (JxlDecoderProcessInput(decoder) != BASIC || JxlDecoderGetBasicInfo(decoder, &info)) goto done;
    if ((info.width != *width || info.height != *height) &&
        (info.width != *height || info.height != *width)) goto done;
    if (JxlDecoderProcessInput(decoder) != COLOR) goto done;
    JxlEncoding encoding = {0};
    const int gray = info.channels == 1;
    const int srgb = !JxlDecoderGetColorAsEncodedProfile(decoder, 1, &encoding) &&
        (encoding.space == 0 || encoding.space == 1) && encoding.white == 1 &&
        (gray || encoding.primaries == 1) && encoding.transfer == 13;
    if (!srgb) {
        size_t profileSize = 0;
        if (JxlDecoderGetICCProfileSize(decoder, 1, &profileSize) ||
            !profileSize || profileSize > 16 * 1024 * 1024) goto done;
        uint8_t *profile = jxl_allocate(&working, profileSize);
        if (!profile) goto done;
        int available = JxlDecoderGetColorAsICCProfile(decoder, 1, profile, profileSize)
            ? 0 : open_transform(&rows, gray, profile, profileSize);
        jxl_release(&working, profile);
        if (available <= 0) {
            success = available;
            goto done;
        }
    }
    if (JxlDecoderProcessInput(decoder) != NEED_BUFFER) goto done;
    if (rows.transform || info.associatedAlpha) {
        const JxlFormat floating = {gray ? 2u : 4u, 0, 0, 0};
        rows.components = gray ? 2 : 4;
        rows.associated = info.associatedAlpha;
        rows.rgba = rgba;
        rows.width = info.width;
        rows.height = info.height;
        if (JxlDecoderSetImageOutCallback(decoder, &floating, output_colors, &rows)) goto done;
    } else {
        size_t actualSize = 0;
        if (JxlDecoderImageOutBufferSize(decoder, &format, &actualSize) ||
            actualSize != outputSize ||
            JxlDecoderSetImageOutBuffer(decoder, &format, rgba, outputSize)) goto done;
    }
    if (JxlDecoderProcessInput(decoder) != FULL ||
        (rows.rgba && rows.written != outputSize / 4)) goto done;
    *width = info.width;
    *height = info.height;
    success = 1;
done:
    JxlDecoderDestroy(decoder);
    if (rows.transform) rows.destroy(rows.transform);
    if (rows.library) unload(rows.library);
    return success;
}

static int run(int format, const uint8_t *bytes, size_t length, uint32_t *width,
               uint32_t *height, size_t working, uint8_t *rgba, size_t outputSize) {
    Library library = NULL;
    if (format == RUNE_IMAGE_AVIF) {
#if defined(_WIN32)
        library = load("avif.dll");
        if (!library) library = load("libavif.dll");
#else
        library = load("libavif.so.16");
        if (!library) library = load("libavif.so");
#endif
        if (!library) return -1;
        int result = decode_avif(library, bytes, length, *width, *height, rgba);
        unload(library);
        return result;
    }
    if (format != RUNE_IMAGE_JXL) return -1;
#if defined(_WIN32)
    library = load("jxl.dll");
    if (!library) library = load("libjxl.dll");
#else
    library = load("libjxl.so.0.11");
    if (!library) library = load("libjxl.so.0.10");
    if (!library) library = load("libjxl.so");
#endif
    int result = library ? decode_jxl(library, bytes, length,
                                     width, height, working, rgba, outputSize) : -1;
    if (library) unload(library);
    return result;
}

int rune_image_modern_available(int format) {
    uint32_t dimension = 0;
    return run(format, NULL, 0, &dimension, &dimension, 0, NULL, 0) == 1;
}

int rune_image_decode_modern(int format, const uint8_t *data, size_t size,
                             uint32_t *width, uint32_t *height, size_t working_bytes,
                             uint8_t *rgba, size_t output_bytes) {
    if (!data || !size || !width || !height || !*width || !*height || !rgba ||
        output_bytes % 4 || (uint64_t)*width * *height != output_bytes / 4) return 0;
    return run(format, data, size, width, height, working_bytes, rgba, output_bytes);
}
#endif
