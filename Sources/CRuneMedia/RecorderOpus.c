#if defined(_WIN32) || (defined(__linux__) && !defined(__ANDROID__))
#include "RuneMicrophone.h"
#include <stdio.h>
#include <stdlib.h>
#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
typedef HMODULE OpusLibrary;
#define RUNE_OPUS_SYMBOL GetProcAddress
#define RUNE_OPUS_UNLOAD FreeLibrary
#else
#include <dlfcn.h>
typedef void *OpusLibrary;
#define RUNE_OPUS_SYMBOL dlsym
#define RUNE_OPUS_UNLOAD dlclose
#endif

/* The encoder and dynamically loaded library have the same owner. Other
 * recorder formats never load or link an Opus dependency. */
typedef void *(*OpusCreate)(int32_t, int, int, int *);
typedef int32_t (*OpusEncode)(void *, const float *, int, unsigned char *, int32_t);
typedef void (*OpusDestroy)(void *);
struct RuneMicOpus {
    OpusLibrary library;
    OpusEncode encode;
    OpusDestroy destroy;
    void *encoder;
    size_t samples;
};

static OpusCreate bind_opus(RuneMicOpus *opus, OpusLibrary library) {
    if (!library) return NULL;
    OpusCreate create = (OpusCreate)RUNE_OPUS_SYMBOL(library, "opus_encoder_create");
    OpusEncode encode = (OpusEncode)RUNE_OPUS_SYMBOL(library, "opus_encode_float");
    OpusDestroy destroy = (OpusDestroy)RUNE_OPUS_SYMBOL(library, "opus_encoder_destroy");
    if (!create || !encode || !destroy) {
        RUNE_OPUS_UNLOAD(library);
        return NULL;
    }
    opus->library = library;
    opus->encode = encode;
    opus->destroy = destroy;
    return create;
}

void rune_mic_opus_close(RuneMicOpus *opus) {
    if (!opus) return;
    if (opus->encoder) opus->destroy(opus->encoder);
    if (opus->library) RUNE_OPUS_UNLOAD(opus->library);
    free(opus);
}

RuneMicOpus *rune_mic_opus_open(uint16_t channels, char *error, size_t capacity) {
    if (channels != 1 && channels != 2) {
        if (error && capacity) snprintf(error, capacity, "Opus requires mono or stereo audio");
        return NULL;
    }
    RuneMicOpus *opus = calloc(1, sizeof(*opus));
    if (!opus) {
        if (error && capacity) snprintf(error, capacity, "Could not allocate Opus encoder");
        return NULL;
    }
#ifdef _WIN32
    OpusCreate create = bind_opus(opus, LoadLibraryExW(L"opus.dll", NULL, LOAD_LIBRARY_SEARCH_DEFAULT_DIRS));
    if (!create) create = bind_opus(opus, LoadLibraryExW(L"libopus-0.dll", NULL, LOAD_LIBRARY_SEARCH_DEFAULT_DIRS));
    const char *requirement = "Opus/WebM recording requires opus.dll or libopus-0.dll";
#else
    OpusCreate create = bind_opus(opus, dlopen("libopus.so.0", RTLD_NOW | RTLD_LOCAL));
    const char *requirement = "Opus/WebM recording requires libopus.so.0";
#endif
    if (!create) {
        if (error && capacity) snprintf(error, capacity, "%s with Opus encoder support", requirement);
        free(opus);
        return NULL;
    }
    int status = 0;
    opus->encoder = create(48000, channels, 2049 /* OPUS_APPLICATION_AUDIO */, &status);
    if (!opus->encoder || status != 0) {
        if (error && capacity) snprintf(error, capacity, "Could not initialize Opus encoder (error %d)", status);
        rune_mic_opus_close(opus);
        return NULL;
    }
    opus->samples = 960u * channels;
    return opus;
}

int32_t rune_mic_opus_encode(RuneMicOpus *opus, const float *pcm, size_t samples, uint8_t *packet, size_t capacity) {
    if (!opus || !pcm || !packet || samples != opus->samples || !capacity || capacity > INT32_MAX) return -1;
    return opus->encode(opus->encoder, pcm, 960, packet, (int32_t)capacity);
}
#endif
