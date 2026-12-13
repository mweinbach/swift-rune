#include "RuneHEIF.h"
#include <string.h>

/* Stable libheif C ABI. Load once on first use so desktop clients can ship
 * without a development SDK or a required load-time dependency on libheif. */
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
typedef HMODULE Library;
#define OPEN(name) LoadLibraryExA(name, NULL, LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32)
#define GET(lib, symbol) ((void *)GetProcAddress(lib, symbol))
#define CLOSE(lib) FreeLibrary(lib)
#else
#include <dlfcn.h>
#include <pthread.h>
typedef void *Library;
#define OPEN(name) dlopen(name, RTLD_LOCAL | RTLD_LAZY)
#define GET(lib, symbol) dlsym(lib, symbol)
#define CLOSE(lib) dlclose(lib)
#endif

typedef struct { int code, subcode; const char *message; } Error;
typedef struct { uint8_t version; int primaries, transfer; } Nclx;
typedef struct {
    Error (*init)(void *);
    void *(*context_alloc)(void);
    void (*context_free)(void *);
    Error (*context_read_from_memory)(void *, const void *, size_t, const void *);
    void (*context_set_max_decoding_threads)(void *, int);
    void (*context_set_maximum_image_size_limit)(void *, int);
    Error (*context_get_primary_image_handle)(void *, void **);
    void (*image_handle_release)(void *);
    int (*image_handle_get_width)(const void *);
    int (*image_handle_get_height)(const void *);
    int (*image_handle_get_ispe_width)(const void *);
    int (*image_handle_get_ispe_height)(const void *);
    int (*image_handle_has_alpha_channel)(const void *);
    int (*image_handle_is_premultiplied_alpha)(const void *);
    uint32_t (*image_handle_get_color_profile_type)(const void *);
    size_t (*image_handle_get_raw_color_profile_size)(const void *);
    Error (*image_handle_get_raw_color_profile)(const void *, void *);
    Error (*image_handle_get_nclx_color_profile)(const void *, Nclx **);
    void (*nclx_color_profile_free)(Nclx *);
    Error (*decode_image)(const void *, void **, int, int, const void *);
    void (*image_release)(void *);
    int (*image_get_width)(const void *, int);
    int (*image_get_height)(const void *, int);
    const uint8_t *(*image_get_plane_readonly)(const void *, int, int *);
} Codec;

static Codec codec;
static int resolve(Library lib) {
    Codec api = {0};
#define OPTIONAL(name) api.name = GET(lib, "heif_" #name)
#define REQUIRED(name) do { OPTIONAL(name); if (!api.name) return 0; } while (0)
    REQUIRED(context_alloc);
    REQUIRED(context_free);
    api.context_read_from_memory = GET(lib, "heif_context_read_from_memory_without_copy");
    if (!api.context_read_from_memory) REQUIRED(context_read_from_memory);
    OPTIONAL(context_set_max_decoding_threads);
    OPTIONAL(context_set_maximum_image_size_limit);
    REQUIRED(context_get_primary_image_handle);
    REQUIRED(image_handle_release);
    REQUIRED(image_handle_get_width);
    REQUIRED(image_handle_get_height);
    OPTIONAL(image_handle_get_ispe_width);
    OPTIONAL(image_handle_get_ispe_height);
    REQUIRED(image_handle_has_alpha_channel);
    OPTIONAL(image_handle_is_premultiplied_alpha);
    OPTIONAL(image_handle_get_color_profile_type);
    OPTIONAL(image_handle_get_raw_color_profile_size);
    OPTIONAL(image_handle_get_raw_color_profile);
    OPTIONAL(image_handle_get_nclx_color_profile);
    OPTIONAL(nclx_color_profile_free);
    REQUIRED(decode_image);
    REQUIRED(image_release);
    REQUIRED(image_get_width);
    REQUIRED(image_get_height);
    REQUIRED(image_get_plane_readonly);
    OPTIONAL(init);
    if (api.init && api.init(NULL).code != 0) return 0;
    codec = api;
    return 1;
#undef OPTIONAL
#undef REQUIRED
}

static void load_codec(void) {
    static const char *const libraries[] = {
#ifdef _WIN32
        "heif.dll", "libheif.dll", "libheif-1.dll",
#elif defined(__APPLE__)
        "libheif.1.dylib", "/opt/homebrew/lib/libheif.1.dylib", "/usr/local/lib/libheif.1.dylib", "libheif.dylib",
#else
        "libheif.so.1", "libheif.so",
#endif
    };
    for (size_t i = 0; i < sizeof(libraries) / sizeof(libraries[0]); ++i) {
        Library library = OPEN(libraries[i]);
        if (!library) continue;
        if (resolve(library)) return;  /* Keep successful symbols live for the process. */
        CLOSE(library);
    }
}

#ifdef _WIN32
static BOOL CALLBACK load_once(PINIT_ONCE once, PVOID param, PVOID *ctx) {
    (void)once; (void)param; (void)ctx;
    load_codec();
    return TRUE;
}
#endif

int rune_heif_available(void) {
#ifdef _WIN32
    static INIT_ONCE once = INIT_ONCE_STATIC_INIT;
    InitOnceExecuteOnce(&once, load_once, NULL, NULL);
#else
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, load_codec);
#endif
    return codec.decode_image != NULL;
}

static int failed(RuneHEIFImage *out, Error status) {
    out->error = status.code;
    out->suberror = status.subcode;
    out->message = status.message;
    return status.code != 0;
}

void rune_heif_open(RuneHEIFImage *out, const uint8_t *bytes, size_t length, int max_side) {
    memset(out, 0, sizeof(*out));
    if (!rune_heif_available()) {
        failed(out, (Error){-1, 0, "libheif was not found or is incompatible"});
        return;
    }
    void *ctx = out->context = codec.context_alloc();
    if (!ctx) {
        failed(out, (Error){6, 0, "heif_context_alloc returned null"});
        return;
    }
    if (codec.context_set_max_decoding_threads) codec.context_set_max_decoding_threads(ctx, 0);
    if (codec.context_set_maximum_image_size_limit) codec.context_set_maximum_image_size_limit(ctx, max_side);
    if (failed(out, codec.context_read_from_memory(ctx, bytes, length, NULL))) return;
    if (failed(out, codec.context_get_primary_image_handle(ctx, &out->handle))) return;
    const void *handle = out->handle;
    if (!handle) {
        failed(out, (Error){2, 0, "missing primary image handle"});
        return;
    }
    if (codec.image_handle_get_ispe_width && codec.image_handle_get_ispe_height) {
        out->ispe_width = codec.image_handle_get_ispe_width(handle);
        out->ispe_height = codec.image_handle_get_ispe_height(handle);
    }
    out->width = codec.image_handle_get_width(handle);
    out->height = codec.image_handle_get_height(handle);
    out->has_alpha = codec.image_handle_has_alpha_channel(handle);
    out->premultiplied = out->has_alpha && codec.image_handle_is_premultiplied_alpha &&
                         codec.image_handle_is_premultiplied_alpha(handle);
}

void rune_heif_decode(RuneHEIFImage *out) {
    enum { rgb = 1, packed_rgb = 10, packed_rgba = 11, interleaved = 10 };
    const void *handle = out->handle;
    if (!handle || out->error || out->image) return;
    if (codec.image_handle_get_color_profile_type) {
        const uint32_t kind = codec.image_handle_get_color_profile_type(handle);
        if ((kind == 0x72494343 || kind == 0x70726f66) &&  /* rICC or prof */
            codec.image_handle_get_raw_color_profile_size && codec.image_handle_get_raw_color_profile) {
            out->icc_size = codec.image_handle_get_raw_color_profile_size(handle);
        } else if (kind == 0x6e636c78 && codec.image_handle_get_nclx_color_profile && codec.nclx_color_profile_free) {
            Nclx *metadata = NULL;
            Error status = codec.image_handle_get_nclx_color_profile(handle, &metadata);
            if (status.code == 0 && metadata) {
                out->primaries = metadata->primaries;
                out->transfer = metadata->transfer;
            }
            if (metadata) codec.nclx_color_profile_free(metadata);
        }
    }
    if (failed(out, codec.decode_image(handle, &out->image, rgb,
                                       out->has_alpha ? packed_rgba : packed_rgb, NULL))) return;
    if (!out->image) {
        failed(out, (Error){1, 0, "heif_decode_image returned null image"});
        return;
    }
    out->width = codec.image_get_width(out->image, interleaved);
    out->height = codec.image_get_height(out->image, interleaved);
    out->plane = codec.image_get_plane_readonly(out->image, interleaved, &out->stride);
}

int rune_heif_icc(const RuneHEIFImage *input, uint8_t *bytes, size_t length) {
    return length && length == input->icc_size && input->handle && codec.image_handle_get_raw_color_profile &&
           codec.image_handle_get_raw_color_profile(input->handle, bytes).code == 0;
}

void rune_heif_release(RuneHEIFImage *input) {
    if (input->image) codec.image_release(input->image);
    if (input->handle) codec.image_handle_release(input->handle);
    if (input->context) codec.context_free(input->context);
    memset(input, 0, sizeof(*input));
}
