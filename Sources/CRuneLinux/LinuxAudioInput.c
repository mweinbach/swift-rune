#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneLinuxAudio.h"
#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* Public libpulse ABI prefixes. Keep the optional dependencies runtime-loaded, as for output.
 * Each borrowed field is read while libpulse owns the corresponding introspection callback. */
typedef struct { int format; uint32_t rate; uint8_t channels; } SampleSpec;
typedef struct { uint32_t maxlength, tlength, prebuf, minreq, fragsize; } BufferAttr;
typedef struct { uint8_t channels; int map[32]; } ChannelMap;
typedef struct { uint8_t channels; uint32_t values[32]; } Volume;
typedef struct {
    const char *user_name, *host_name, *server_version, *server_name;
    SampleSpec sample_spec;
    const char *default_sink_name, *default_source_name;
} ServerInfo;
typedef struct {
    const char *name;
    uint32_t index;
    const char *description;
    SampleSpec sample_spec;
    ChannelMap channel_map;
    uint32_t owner_module;
    Volume volume;
    int mute;
    uint32_t monitor_of_sink;
    const char *monitor_of_sink_name;
} SourceInfo;

static struct {
    void *(*loop_new)(void);
    void *(*loop_api)(void *);
    int (*prepare)(void *, int);
    int (*poll)(void *);
    int (*dispatch)(void *);
    void (*free_loop)(void *);
    void *(*context_new)(void *, const char *);
    int (*connect)(void *, const char *, int, const void *);
    void (*disconnect)(void *);
    void (*unref)(void *);
    int (*state)(const void *);
    void *(*server)(void *, void (*)(void *, const ServerInfo *, void *), void *);
    void *(*sources)(void *, void (*)(void *, const SourceInfo *, int, void *), void *);
    int (*op_state)(const void *);
    void (*cancel)(void *);
    void (*op_unref)(void *);
    const char *(*error)(int);
    void *(*open)(const char *, const char *, int, const char *, const char *, const SampleSpec *,
                  const ChannelMap *, const BufferAttr *, int *);
    int (*read)(void *, void *, size_t, int *);
    void (*close)(void *);
    int can_query;
} pulse;

static struct {
    int (*hints)(int, const char *, void ***);
    char *(*hint)(const void *, const char *);
    int (*free_hints)(void **);
    int (*open)(void **, const char *, int, int);
    int (*configure)(void *, int, int, unsigned, unsigned, int, unsigned);
    long (*read)(void *, void *, unsigned long);
    int (*recover)(void *, int, int);
    int (*drop)(void *);
    int (*close)(void *);
    const char *(*error)(int);
} alsa;

static pthread_once_t loaded = PTHREAD_ONCE_INIT;
static void load_audio(void) {
    void *module = dlopen("libpulse.so.0", RTLD_LAZY | RTLD_LOCAL);
    if (module) {
        pulse.loop_new = dlsym(module, "pa_mainloop_new");
        pulse.loop_api = dlsym(module, "pa_mainloop_get_api");
        pulse.prepare = dlsym(module, "pa_mainloop_prepare");
        pulse.poll = dlsym(module, "pa_mainloop_poll");
        pulse.dispatch = dlsym(module, "pa_mainloop_dispatch");
        pulse.free_loop = dlsym(module, "pa_mainloop_free");
        pulse.context_new = dlsym(module, "pa_context_new");
        pulse.connect = dlsym(module, "pa_context_connect");
        pulse.disconnect = dlsym(module, "pa_context_disconnect");
        pulse.unref = dlsym(module, "pa_context_unref");
        pulse.state = dlsym(module, "pa_context_get_state");
        pulse.server = dlsym(module, "pa_context_get_server_info");
        pulse.sources = dlsym(module, "pa_context_get_source_info_list");
        pulse.op_state = dlsym(module, "pa_operation_get_state");
        pulse.cancel = dlsym(module, "pa_operation_cancel");
        pulse.op_unref = dlsym(module, "pa_operation_unref");
        pulse.error = dlsym(module, "pa_strerror");
        pulse.can_query = pulse.loop_new && pulse.loop_api && pulse.prepare && pulse.poll &&
            pulse.dispatch && pulse.free_loop && pulse.context_new && pulse.connect &&
            pulse.disconnect && pulse.unref && pulse.state && pulse.server && pulse.sources &&
            pulse.op_state && pulse.cancel && pulse.op_unref;
    }
    module = dlopen("libpulse-simple.so.0", RTLD_LAZY | RTLD_LOCAL);
    if (module) {
        pulse.open = dlsym(module, "pa_simple_new");
        pulse.read = dlsym(module, "pa_simple_read");
        pulse.close = dlsym(module, "pa_simple_free");
    }
    module = dlopen("libasound.so.2", RTLD_LAZY | RTLD_LOCAL);
    if (module) {
        alsa.hints = dlsym(module, "snd_device_name_hint");
        alsa.hint = dlsym(module, "snd_device_name_get_hint");
        alsa.free_hints = dlsym(module, "snd_device_name_free_hint");
        alsa.open = dlsym(module, "snd_pcm_open");
        alsa.configure = dlsym(module, "snd_pcm_set_params");
        alsa.read = dlsym(module, "snd_pcm_readi");
        alsa.recover = dlsym(module, "snd_pcm_recover");
        alsa.drop = dlsym(module, "snd_pcm_drop");
        alsa.close = dlsym(module, "snd_pcm_close");
        alsa.error = dlsym(module, "snd_strerror");
    }
}

typedef struct {
    char *default_name;
    size_t capacity;
    RunePulseSourceVisitor visitor;
    void *context;
    int done;
} SourceQuery;

static void read_server(void *context, const ServerInfo *info, void *user) {
    (void)context;
    SourceQuery *query = user;
    if (info && info->default_source_name && query->default_name && query->capacity)
        snprintf(query->default_name, query->capacity, "%s", info->default_source_name);
}

static void read_source(void *context, const SourceInfo *info, int end, void *user) {
    (void)context;
    SourceQuery *query = user;
    if (end != 0) {
        if (query->done >= 0) query->done = end;
    } else if (info && info->name && query->visitor) {
        query->visitor(query->context, info->name, info->description, info->sample_spec.rate,
                       info->sample_spec.channels, info->monitor_of_sink, info->monitor_of_sink_name);
    }
}

static int64_t monotonic_ms(void) {
    struct timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    return (int64_t)time.tv_sec * 1000 + time.tv_nsec / 1000000;
}

static int pump(void *loop, void *context, int64_t deadline) {
    /* PA_CONTEXT_FAILED and TERMINATED follow READY in pa_context_state_t. */
    if (monotonic_ms() >= deadline || pulse.state(context) > 4) return 0;
    return pulse.prepare(loop, 50000) >= 0 && pulse.poll(loop) >= 0 && pulse.dispatch(loop) >= 0;
}

static int operation_running(void *operation) {
    return operation && pulse.op_state(operation) == 0;
}

static void end_operation(void *operation) {
    if (!operation) return;
    if (operation_running(operation)) pulse.cancel(operation);
    pulse.op_unref(operation);
}

static int query_pulse_sources(void *user, RunePulseSourceVisitor visitor, char *default_name,
                               size_t capacity, int timeout_ms) {
    if (default_name && capacity) default_name[0] = 0;
    if (!pulse.can_query) return 0;
    void *loop = pulse.loop_new();
    if (!loop) return 0;
    void *api = pulse.loop_api(loop);
    void *context = api ? pulse.context_new(api, "Rune") : NULL;
    void *server = NULL, *sources = NULL;
    int ok = 0;
    SourceQuery query = {default_name, capacity, visitor, user, 0};
    /* PA_CONTEXT_NOAUTOSPAWN avoids launching a sound server just to populate a picker. */
    if (!context || pulse.connect(context, NULL, 1, NULL) < 0) goto done;
    const int64_t deadline = monotonic_ms() + timeout_ms;
    while (pulse.state(context) != 4) if (!pump(loop, context, deadline)) goto done;
    /* Submit both requests before pumping. The server name is optional and both operations
     * share one deadline. No callback can outlive the borrowed stack storage below. */
    server = pulse.server(context, read_server, &query);
    if (visitor) {
        sources = pulse.sources(context, read_source, &query);
        if (!sources) goto done;
    }
    while (operation_running(server) || operation_running(sources)) {
        if (!pump(loop, context, deadline)) goto done;
    }
    if (sources) {
        ok = pulse.op_state(sources) == 1 && query.done > 0;
    } else {
        ok = default_name && capacity && default_name[0];
    }
done:
    end_operation(sources);
    end_operation(server);
    if (context) {
        pulse.disconnect(context);
        pulse.unref(context);
    }
    pulse.free_loop(loop);
    return ok;
}

int rune_linux_pulse_sources(void *user, RunePulseSourceVisitor visitor, char *default_name, size_t capacity) {
    pthread_once(&loaded, load_audio);
    return query_pulse_sources(user, visitor, default_name, capacity, 2000);
}

void rune_linux_alsa_hints(void *context, RuneAlsaHintVisitor visit) {
    pthread_once(&loaded, load_audio);
    if (!visit || !alsa.hints || !alsa.hint || !alsa.free_hints) return;
    void **hints = NULL;
    if (alsa.hints(-1, "pcm", &hints) < 0 || !hints) return;
    for (void **h = hints; *h; ++h) {
        char *name = alsa.hint(*h, "NAME");
        char *desc = alsa.hint(*h, "DESC");
        char *io = alsa.hint(*h, "IOID");
        if (name) visit(context, name, desc, io);
        free(name);
        free(desc);
        free(io);
    }
    alsa.free_hints(hints);
}

struct RuneLinuxCapture {
    void *handle;
    int is_pulse;
    uint16_t channels;
};

RuneLinuxCapture *rune_linux_capture_open(const char *device, uint32_t rate, uint16_t channels,
                                          int *pulse_code, int *alsa_code, char *error, size_t capacity) {
    pthread_once(&loaded, load_audio);
    if (!pulse_code || !alsa_code || !channels || channels > 8 || rate < 8000 || rate > 192000) return NULL;
    *pulse_code = 0;
    *alsa_code = 0;
    RuneLinuxCapture *input = calloc(1, sizeof(*input));
    if (!input) return NULL;
    input->channels = channels;
    if (pulse.open && pulse.read && pulse.close) {
        const SampleSpec spec = {5 /* PA_SAMPLE_FLOAT32LE */, rate, (uint8_t)channels};
        unsigned frames = rate / 50;
        if (frames < 128) frames = 128;
        if (frames > 2048) frames = 2048;
        const BufferAttr attr = {UINT32_MAX, UINT32_MAX, UINT32_MAX, UINT32_MAX, frames * channels * 4};
        input->handle = pulse.open(NULL, "Rune", 2 /* PA_STREAM_RECORD */, device, "Audio Input",
                                   &spec, NULL, &attr, pulse_code);
        if (input->handle) {
            input->is_pulse = 1;
            return input;
        }
    }
    if (alsa.open && alsa.configure && alsa.read && alsa.recover && alsa.drop && alsa.close) {
        int rc = alsa.open(&input->handle, device ? device : "default", 1 /* CAPTURE */, 0);
        if (rc >= 0 && input->handle) {
            /* SND_PCM_FORMAT_FLOAT_LE, SND_PCM_ACCESS_RW_INTERLEAVED, allow resampling. */
            rc = alsa.configure(input->handle, 14, 3, channels, rate, 1, 40000);
            if (rc >= 0) return input;
            alsa.close(input->handle);
        }
        *alsa_code = rc;
    }
    if (error && capacity) {
        const char *pulse_text = pulse.error && *pulse_code ? pulse.error(*pulse_code) : NULL;
        const char *alsa_text = alsa.error && *alsa_code ? alsa.error(*alsa_code) : NULL;
        snprintf(error, capacity, "PulseAudio: %s, ALSA: %s",
                 pulse_text ? pulse_text : "unavailable", alsa_text ? alsa_text : "unavailable");
    }
    free(input);
    return NULL;
}

int rune_linux_capture_is_pulse(RuneLinuxCapture *input) { return input && input->is_pulse; }

int rune_linux_capture_read(RuneLinuxCapture *input, float *pcm, uint32_t frames, char *error, size_t capacity) {
    if (!input || !pcm || !frames || frames > 8192) return -1;
    if (input->is_pulse) {
        int code = 0;
        if (pulse.read(input->handle, pcm, frames * input->channels * sizeof(float), &code) == 0) return (int)frames;
        const char *reason = pulse.error ? pulse.error(code) : NULL;
        if (error && capacity) snprintf(error, capacity, "PulseAudio: %s", reason ? reason : "read failed");
    } else {
        long count = alsa.read(input->handle, pcm, frames);
        if (count >= 0) return (int)(count <= frames ? count : frames);
        int recovered = alsa.recover(input->handle, (int)count, 1);
        if (recovered >= 0) return 0;
        const char *reason = alsa.error ? alsa.error(recovered) : NULL;
        if (error && capacity) snprintf(error, capacity, "ALSA: %s", reason ? reason : "read failed");
    }
    return -1;
}

void rune_linux_capture_close(RuneLinuxCapture *input) {
    if (!input) return;
    if (input->is_pulse) pulse.close(input->handle);
    else {
        alsa.drop(input->handle);
        alsa.close(input->handle);
    }
    free(input);
}
#endif
