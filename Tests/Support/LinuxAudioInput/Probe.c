/* Exercise the libpulse and ALSA ABI and asynchronous operation lifetimes without opening
 * any hardware or depending on a running sound server. */
#include <assert.h>
#include "../../../Sources/CRuneLinux/LinuxAudioInput.c"

enum QueryMode {
    Complete, ConnectionFailed, Disconnected, Timeout, NoServer, NoSources,
    Cancelled, BadEnd, DefaultOnly
};
static struct {
    enum QueryMode mode;
    int loop_frees, disconnects, unrefs, operation_frees, cancels;
    int server_state, sources_state, dispatched, server_sent, sources_sent, visited;
    void *server_user, *sources_user;
    void (*server_reply)(void *, const ServerInfo *, void *);
    void (*source_reply)(void *, const SourceInfo *, int, void *);
} query;

static void *loop_new(void) { return &query; }
static void *loop_api(void *loop) { return loop; }
static int prepare(void *loop, int timeout) {
    assert(loop == &query && timeout == 50000);
    return 0;
}
static int poll_events(void *loop) { assert(loop == &query); return 0; }
static int dispatch(void *loop) {
    assert(loop == &query);
    assert(query.server_sent && (query.mode == DefaultOnly || query.sources_sent));
    ++query.dispatched;
    if (query.mode == Timeout || query.mode == Disconnected) return 0;
    if (query.server_reply) {
        const ServerInfo info = { .default_source_name = "alsa_input.usb-mic" };
        query.server_reply(&query, &info, query.server_user);
        query.server_state = 1;
    }
    if (query.mode == Cancelled) {
        query.sources_state = 2;
        return 0;
    }
    if (query.source_reply) {
        const SourceInfo mic = {
            .name = "alsa_input.usb-mic", .description = "USB microphone",
            .sample_spec = {5, 48000, 2}, .monitor_of_sink = UINT32_MAX
        };
        const SourceInfo monitor = {
            .name = "alsa_output.main.monitor", .description = "Monitor",
            .sample_spec = {5, 48000, 2}, .monitor_of_sink = 17, .monitor_of_sink_name = "main"
        };
        query.source_reply(&query, &mic, 0, query.sources_user);
        query.source_reply(&query, &monitor, 0, query.sources_user);
        if (query.mode == BadEnd) query.source_reply(&query, NULL, -1, query.sources_user);
        query.source_reply(&query, NULL, 1, query.sources_user);
        query.sources_state = 1;
    }
    return 0;
}
static void free_loop(void *loop) { assert(loop == &query); ++query.loop_frees; }
static void *context_new(void *api, const char *app) { assert(!strcmp(app, "Rune")); return api; }
static int connect_context(void *context, const char *name, int flags, const void *spawn) {
    assert(context == &query && !name && !spawn && flags == 1);
    return 0;
}
static void disconnect_context(void *context) { assert(context == &query); ++query.disconnects; }
static void unref_context(void *context) { assert(context == &query); ++query.unrefs; }
static int context_state(const void *context) {
    assert(context == &query);
    if (query.mode == ConnectionFailed) return 5;
    if (query.mode == Disconnected && query.dispatched) return 6;
    return 4;
}
static void *server_info(void *context, void (*reply)(void *, const ServerInfo *, void *), void *user) {
    assert(context == &query);
    ++query.server_sent;
    if (query.mode == NoServer) return NULL;
    query.server_user = user;
    query.server_reply = reply;
    return &query.server_state;
}
static void *source_info(void *context, void (*reply)(void *, const SourceInfo *, int, void *), void *user) {
    assert(context == &query);
    ++query.sources_sent;
    if (query.mode == NoSources) return NULL;
    query.sources_user = user;
    query.source_reply = reply;
    return &query.sources_state;
}
static int operation_state(const void *operation) { return *(const int *)operation; }
static void cancel_operation(void *operation) {
    assert(operation_state(operation) == 0);
    *(int *)operation = 2;
    ++query.cancels;
}
static void unref_operation(void *operation) {
    assert(operation_state(operation) != 0);
    ++query.operation_frees;
}
static void visit(void *user, const char *name, const char *description, uint32_t rate,
                  uint8_t channels, uint32_t monitor, const char *monitor_name) {
    assert(user == &query && rate == 48000 && channels == 2);
    if (!query.visited) {
        assert(!strcmp(name, "alsa_input.usb-mic") && !strcmp(description, "USB microphone"));
        assert(monitor == UINT32_MAX && !monitor_name);
    } else {
        assert(!strcmp(name, "alsa_output.main.monitor") && !strcmp(description, "Monitor"));
        assert(monitor == 17 && !strcmp(monitor_name, "main"));
    }
    ++query.visited;
}

static void check_query(enum QueryMode mode, int ok, int operations, int cancellations) {
    char name[128];
    memset(&query, 0, sizeof(query));
    query.mode = mode;
    RunePulseSourceVisitor visitor = mode == DefaultOnly ? NULL : visit;
    const int result = mode == Timeout ? query_pulse_sources(&query, visitor, name, sizeof(name), 0) :
        rune_linux_pulse_sources(&query, visitor, name, sizeof(name));
    assert(result == ok);
    assert(query.operation_frees == operations && query.cancels == cancellations);
    assert(query.disconnects == 1 && query.unrefs == 1 && query.loop_frees == 1);
    if (ok) {
        if (mode == NoServer) assert(!name[0]);
        else assert(!strcmp(name, "alsa_input.usb-mic"));
        assert(query.visited == (mode == DefaultOnly ? 0 : 2));
    }
}

static struct {
    int fail_pulse, reads, pulse_frees, drops, closes, alsa_config;
    long alsa_read;
    int recover;
} capture;

static void *open_pulse(const char *server, const char *app, int direction, const char *device,
                        const char *label, const SampleSpec *spec, const ChannelMap *map,
                        const BufferAttr *attr, int *error) {
    assert(!server && !map && !strcmp(app, "Rune") && !strcmp(label, "Audio Input"));
    assert(direction == 2 && !strcmp(device, "usb"));
    assert(spec->format == 5 && spec->channels == 2 && spec->rate == 48000);
    assert(attr->fragsize == 960 * 2 * sizeof(float));
    *error = capture.fail_pulse;
    return capture.fail_pulse ? NULL : &capture;
}
static int read_pulse(void *handle, void *samples, size_t bytes, int *error) {
    assert(handle == &capture && bytes == 800 * 2 * sizeof(float));
    ++capture.reads;
    memset(samples, 0, bytes);
    *error = capture.fail_pulse;
    return capture.fail_pulse ? -1 : 0;
}
static void close_pulse(void *handle) { assert(handle == &capture); ++capture.pulse_frees; }
static int open_alsa(void **handle, const char *device, int stream, int mode) {
    assert(!strcmp(device, "usb") && stream == 1 && mode == 0);
    *handle = &capture;
    return 0;
}
static int configure_alsa(void *handle, int format, int access, unsigned channels,
                          unsigned rate, int resample, unsigned latency) {
    assert(handle == &capture && format == 14 && access == 3 && channels == 2);
    assert(rate == 48000 && resample == 1 && latency == 40000);
    return capture.alsa_config;
}
static long read_alsa(void *handle, void *samples, unsigned long frames) {
    assert(handle == &capture && samples && frames == 800);
    return capture.alsa_read;
}
static int recover_alsa(void *handle, int error, int silent) {
    assert(handle == &capture && error == -EPIPE && silent == 1);
    return capture.recover;
}
static int drop_alsa(void *handle) { assert(handle == &capture); ++capture.drops; return 0; }
static int close_alsa(void *handle) { assert(handle == &capture); ++capture.closes; return 0; }
static const char *unknown_error(int code) { (void)code; return NULL; }

static void check_capture(void) {
    int pulse_code, alsa_code;
    char error[128];
    float samples[800 * 2];
    RuneLinuxCapture *input = rune_linux_capture_open("usb", 48000, 2, &pulse_code, &alsa_code, error, sizeof(error));
    assert(input && rune_linux_capture_is_pulse(input));
    assert(rune_linux_capture_read(input, samples, 8193, error, sizeof(error)) < 0 && !capture.reads);
    assert(rune_linux_capture_read(input, samples, 800, error, sizeof(error)) == 800);
    capture.fail_pulse = 5;
    assert(rune_linux_capture_read(input, samples, 800, error, sizeof(error)) < 0);
    assert(!strcmp(error, "PulseAudio: read failed"));
    rune_linux_capture_close(input);
    assert(capture.pulse_frees == 1);

    input = rune_linux_capture_open("usb", 48000, 2, &pulse_code, &alsa_code, error, sizeof(error));
    assert(input && !rune_linux_capture_is_pulse(input));
    capture.alsa_read = 321;
    assert(rune_linux_capture_read(input, samples, 800, error, sizeof(error)) == 321);
    capture.alsa_read = 801;
    assert(rune_linux_capture_read(input, samples, 800, error, sizeof(error)) == 800);
    capture.alsa_read = -EPIPE;
    assert(rune_linux_capture_read(input, samples, 800, error, sizeof(error)) == 0);
    capture.recover = -EIO;
    assert(rune_linux_capture_read(input, samples, 800, error, sizeof(error)) < 0);
    assert(!strcmp(error, "ALSA: read failed"));
    rune_linux_capture_close(input);
    assert(capture.drops == 1 && capture.closes == 1);

    capture.alsa_config = -ENODEV;
    input = rune_linux_capture_open("usb", 48000, 2, &pulse_code, &alsa_code, error, sizeof(error));
    assert(!input && pulse_code == 5 && alsa_code == -ENODEV && capture.closes == 2);
    assert(!strcmp(error, "PulseAudio: unavailable, ALSA: unavailable"));
}

static void install(void) {
    pulse.loop_new = loop_new;
    pulse.loop_api = loop_api;
    pulse.prepare = prepare;
    pulse.poll = poll_events;
    pulse.dispatch = dispatch;
    pulse.free_loop = free_loop;
    pulse.context_new = context_new;
    pulse.connect = connect_context;
    pulse.disconnect = disconnect_context;
    pulse.unref = unref_context;
    pulse.state = context_state;
    pulse.server = server_info;
    pulse.sources = source_info;
    pulse.op_state = operation_state;
    pulse.cancel = cancel_operation;
    pulse.op_unref = unref_operation;
    pulse.can_query = 1;
    pulse.open = open_pulse;
    pulse.read = read_pulse;
    pulse.close = close_pulse;
    pulse.error = unknown_error;
    alsa.open = open_alsa;
    alsa.configure = configure_alsa;
    alsa.read = read_alsa;
    alsa.recover = recover_alsa;
    alsa.drop = drop_alsa;
    alsa.close = close_alsa;
    alsa.error = unknown_error;
}

int main(void) {
    pthread_once(&loaded, install);
    check_query(Complete, 1, 2, 0);
    check_query(DefaultOnly, 1, 1, 0);
    check_query(NoServer, 1, 1, 0);
    check_query(NoSources, 0, 1, 1);
    check_query(ConnectionFailed, 0, 0, 0);
    check_query(Disconnected, 0, 2, 2);
    check_query(Timeout, 0, 2, 2);
    check_query(Cancelled, 0, 2, 0);
    check_query(BadEnd, 0, 2, 0);
    check_capture();
    puts("PulseAudio introspection, capture fallback, loss and cleanup passed");
    return 0;
}
