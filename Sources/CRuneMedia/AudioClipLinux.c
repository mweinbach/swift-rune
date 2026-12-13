#if defined(__linux__) && !defined(__ANDROID__)
#include "CRuneMedia.h"
#include "GStreamerDiagnostics.h"
#include <gst/app/gstappsink.h>
#include <gst/app/gstappsrc.h>
#include <gst/audio/gstaudiometa.h>
#include <string.h>

typedef struct {
    const uint8_t *bytes;
    size_t length;
    size_t position;
} RuneClipSource;

static void provide_bytes(GstAppSrc *source, guint requested, gpointer user) {
    RuneClipSource *asset = user;
    if (asset->position >= asset->length) {
        gst_app_src_end_of_stream(source);
        return;
    }
    size_t size = requested == G_MAXUINT || requested == 0 ? 65536 : requested;
    size = MIN(size, asset->length - asset->position);
    size = MIN(size, 4 * 1024 * 1024);
    GstBuffer *chunk = gst_buffer_new_allocate(NULL, size, NULL);
    if (!chunk) {
        gst_app_src_end_of_stream(source);
        return;
    }
    gst_buffer_fill(chunk, 0, asset->bytes + asset->position, size);
    GST_BUFFER_OFFSET(chunk) = asset->position;
    asset->position += size;
    GST_BUFFER_OFFSET_END(chunk) = asset->position;
    gst_app_src_push_buffer(source, chunk);
}

static gboolean seek_bytes(GstAppSrc *source, guint64 position, gpointer user) {
    (void)source;
    RuneClipSource *asset = user;
    if (position > asset->length) return FALSE;
    asset->position = (size_t)position;
    return TRUE;
}

typedef struct {
    GstAppSink *output;
    gboolean faad;
    gboolean opus;
    int preroll_channels;
    gboolean started;
    gboolean in_preroll;
} RuneClipDecoder;

static void release_decoder(gpointer data) {
    RuneClipDecoder *decoder = data;
    gst_object_unref(decoder->output);
    g_free(decoder);
}

static gboolean is_opus_header(GstBuffer *packet) {
    return packet && gst_buffer_get_size(packet) >= 19 &&
           !gst_buffer_memcmp(packet, 0, "OpusHead", 8);
}

static void normalize_opus_header(GstBuffer *header) {
    const guint32 rate = GUINT32_TO_LE(48000);
    // Swift applies and accounts for pre-skip after receiving the raw clip.
    const guint16 zero = 0;
    gst_buffer_fill(header, 10, &zero, sizeof(zero));
    gst_buffer_fill(header, 12, &rate, sizeof(rate));
}

// Opus pre-skip, granules and clip samples all use the 48 kHz clock. The input
// rate in OpusHead is informational, but opusdec can choose it as its output
// rate. Keep the caps and the in-band copy of the header identical so that
// the decoder recognizes the latter as metadata, never as an audio packet.
static void set_opus_headers(GstCaps *caps, const GValue *headers) {
    if (!headers || !GST_VALUE_HOLDS_ARRAY(headers) || !gst_value_array_get_size(headers)) return;
    const GValue *entry = gst_value_array_get_value(headers, 0);
    GstBuffer *first = GST_VALUE_HOLDS_BUFFER(entry) ? gst_value_get_buffer(entry) : NULL;
    if (!is_opus_header(first)) return;
    GstBuffer *head = gst_buffer_copy(first);
    if (!head) return;
    normalize_opus_header(head);
    // The libav plugin reads channel mapping and Q8 gain from codec_data.
    gst_caps_set_simple(caps, "codec_data", GST_TYPE_BUFFER, head, NULL);
    GValue replacement = G_VALUE_INIT;
    GValue updated = G_VALUE_INIT;
    g_value_init(&updated, GST_TYPE_ARRAY);
    g_value_init(&replacement, GST_TYPE_BUFFER);
    gst_value_take_buffer(&replacement, head);
    gst_value_array_append_and_take_value(&updated, &replacement);
    for (guint i = 1; i < gst_value_array_get_size(headers); i++) {
        gst_value_array_append_value(&updated, gst_value_array_get_value(headers, i));
    }
    gst_structure_take_value(gst_caps_get_structure(caps, 0), "streamheader", &updated);
}

static void configure_decoder(RuneClipDecoder *decoder, GstPadProbeInfo *info) {
    GstEvent *event = GST_PAD_PROBE_INFO_EVENT(info);
    GstCaps *caps;
    gst_event_parse_caps(event, &caps);
    const GstStructure *audio = gst_caps_get_structure(caps, 0);
    if (audio && gst_structure_has_name(audio, "audio/x-opus")) {
        decoder->opus = TRUE;
        GstCaps *adjusted = gst_caps_copy(caps);
        gst_caps_set_simple(adjusted, "rate", G_TYPE_INT, 48000, NULL);
        set_opus_headers(adjusted, gst_structure_get_value(audio, "streamheader"));
        GstEvent *replacement = gst_event_new_caps(adjusted);
        gst_caps_unref(adjusted);
        gst_event_set_seqnum(replacement, gst_event_get_seqnum(event));
        gst_event_unref(event);
        GST_PAD_PROBE_INFO_DATA(info) = replacement;
        return;
    }
    if (!decoder->faad) return;
    int version, channels;
    decoder->preroll_channels = 0;
    if (!audio || !gst_structure_has_name(audio, "audio/mpeg") ||
        !gst_structure_get_int(audio, "mpegversion", &version) || version != 4 ||
        !gst_structure_get_int(audio, "channels", &channels) || (channels != 1 && channels != 2) ||
        g_strcmp0(gst_structure_get_string(audio, "stream-format"), "raw") ||
        g_strcmp0(gst_structure_get_string(audio, "profile"), "lc")) return;
    decoder->preroll_channels = channels;
    if (channels == 1) {
        // Some FAAD versions report and output two channels for mono AAC.
        GstCaps *mono = gst_caps_new_simple("audio/x-raw", "channels", G_TYPE_INT, 1, NULL);
        gst_app_sink_set_caps(decoder->output, mono);
        gst_caps_unref(mono);
    }
}

// FAAD consumes its first AAC-LC access unit to initialize the overlap
// window without returning any PCM. Prime it with a decode-only zero
// spectrum (SCE or CPE with max_sfb = 0, followed by ID_END). This keeps
// the real first block, including its encoder priming, for the raw clip.
static gboolean prime_faad(RuneClipDecoder *decoder, GstPad *pad, gboolean discontinuity) {
    static const uint8_t mono[] = {0, 0, 0, 7};
    static const uint8_t stereo[] = {32, 0, 0, 0, 0, 0, 14};
    const uint8_t *data = decoder->preroll_channels == 1 ? mono : stereo;
    size_t bytes = decoder->preroll_channels == 1 ? sizeof(mono) : sizeof(stereo);
    GstBuffer *prefix = gst_buffer_new_allocate(NULL, bytes, NULL);
    if (!prefix) return FALSE;
    gst_buffer_fill(prefix, 0, data, bytes);
    GST_BUFFER_FLAG_SET(prefix, GST_BUFFER_FLAG_DECODE_ONLY);
    if (discontinuity) GST_BUFFER_FLAG_SET(prefix, GST_BUFFER_FLAG_DISCONT);
    decoder->in_preroll = TRUE;
    GstFlowReturn status = gst_pad_chain(pad, prefix);
    decoder->in_preroll = FALSE;
    return status == GST_FLOW_OK;
}

/* Preserve priming and padding for AudioTrim.none and Swift's own container edit handling.
 * GstAudioDecoder normally clips both via the segment and via per-packet clipping metadata. */
static GstPadProbeReturn raw_timeline(GstPad *pad, GstPadProbeInfo *info, gpointer data) {
    RuneClipDecoder *decoder = data;
    if (decoder->in_preroll) return GST_PAD_PROBE_OK;
    if (GST_PAD_PROBE_INFO_TYPE(info) & GST_PAD_PROBE_TYPE_EVENT_DOWNSTREAM) {
        GstEvent *event = GST_PAD_PROBE_INFO_EVENT(info);
        if (GST_EVENT_TYPE(event) == GST_EVENT_CAPS && !decoder->started) {
            configure_decoder(decoder, info);
        } else if (GST_EVENT_TYPE(event) == GST_EVENT_SEGMENT) {
            const GstSegment *segment;
            gst_event_parse_segment(event, &segment);
            if (segment->format == GST_FORMAT_TIME) {
                GstSegment full;
                gst_segment_init(&full, GST_FORMAT_TIME);
                GstEvent *replacement = gst_event_new_segment(&full);
                gst_event_set_seqnum(replacement, gst_event_get_seqnum(event));
                gst_event_unref(event);
                GST_PAD_PROBE_INFO_DATA(info) = replacement;
            }
        }
    } else if (GST_PAD_PROBE_INFO_TYPE(info) & GST_PAD_PROBE_TYPE_BUFFER) {
        GstBuffer *buffer = GST_PAD_PROBE_INFO_BUFFER(info);
        if (!decoder->started) {
            decoder->started = TRUE;
            if (decoder->opus && is_opus_header(buffer)) {
                buffer = gst_buffer_make_writable(buffer);
                GST_PAD_PROBE_INFO_DATA(info) = buffer;
                normalize_opus_header(buffer);
            }
            gboolean discontinuity = GST_BUFFER_FLAG_IS_SET(buffer, GST_BUFFER_FLAG_DISCONT);
            if (decoder->preroll_channels && prime_faad(decoder, pad, discontinuity) && discontinuity) {
                buffer = gst_buffer_make_writable(buffer);
                GST_PAD_PROBE_INFO_DATA(info) = buffer;
                GST_BUFFER_FLAG_UNSET(buffer, GST_BUFFER_FLAG_DISCONT);
            }
        }
        const GstMetaInfo *clip = gst_meta_get_info("GstAudioClippingMeta");
        if ((clip && gst_buffer_get_meta(buffer, clip->api)) ||
            GST_BUFFER_FLAG_IS_SET(buffer, GST_BUFFER_FLAG_DECODE_ONLY)) {
            buffer = gst_buffer_make_writable(buffer);
            GST_PAD_PROBE_INFO_DATA(info) = buffer;
            GstMeta *meta = clip ? gst_buffer_get_meta(buffer, clip->api) : NULL;
            if (meta) gst_buffer_remove_meta(buffer, meta);
            GST_BUFFER_FLAG_UNSET(buffer, GST_BUFFER_FLAG_DECODE_ONLY);
        }
    }
    return GST_PAD_PROBE_OK;
}

static void decoder_added(GstBin *top, GstBin *parent, GstElement *element, gpointer sink) {
    (void)top;
    (void)parent;
    GstElementFactory *factory = gst_element_get_factory(element);
    const char *kind = factory ? gst_element_factory_get_metadata(factory, GST_ELEMENT_METADATA_KLASS) : NULL;
    if (!kind || !strstr(kind, "Decoder/Audio")) return;
    GstPad *input = gst_element_get_static_pad(element, "sink");
    if (input) {
        RuneClipDecoder *decoder = g_new0(RuneClipDecoder, 1);
        decoder->output = GST_APP_SINK(gst_object_ref(sink));
        decoder->faad = !g_strcmp0(gst_plugin_feature_get_name(GST_PLUGIN_FEATURE(factory)), "faad");
        gst_pad_add_probe(input, GST_PAD_PROBE_TYPE_BUFFER | GST_PAD_PROBE_TYPE_EVENT_DOWNSTREAM,
                          raw_timeline, decoder, release_decoder);
        gst_object_unref(input);
    }
}

static void diagnostic(char *error, size_t capacity, const char *message) {
    if (error && capacity) g_strlcpy(error, message, capacity);
}

int rune_clip_decode(const uint8_t *bytes, size_t length, int raw,
                     RuneClipSamples emit, void *context, char *error, size_t capacity) {
    if (!bytes || !length || length > G_MAXINT64 || !emit) return 0;
    GError *detail = NULL;
    if (!gst_init_check(NULL, NULL, &detail)) {
        diagnostic(error, capacity, detail ? detail->message : "GStreamer unavailable");
        g_clear_error(&detail);
        return -1;
    }

    RuneClipSource data = { bytes, length, 0 };
    GstElement *pipeline = gst_parse_launch(
        "appsrc name=in ! decodebin ! audioconvert ! audio/x-raw,format=F32LE,layout=interleaved "
        "! appsink name=out sync=false max-buffers=3 wait-on-eos=false enable-last-sample=false", &detail);
    if (!pipeline || detail) {
        if (error && capacity)
            g_snprintf(error, capacity, "%s. %s", detail ? detail->message : "Missing GStreamer audio plugins",
                       rune_gst_plugin_hint);
        g_clear_error(&detail);
        if (pipeline) gst_object_unref(pipeline);
        return -1;
    }
    int result = 0;
    GstBus *bus = gst_element_get_bus(pipeline);
    GstElement *input = gst_bin_get_by_name(GST_BIN(pipeline), "in");
    GstElement *output = gst_bin_get_by_name(GST_BIN(pipeline), "out");
    GstAppSrcCallbacks callbacks = {0};
    callbacks.need_data = provide_bytes;
    callbacks.seek_data = seek_bytes;
    gst_app_src_set_callbacks(GST_APP_SRC(input), &callbacks, &data, NULL);
    gst_app_src_set_stream_type(GST_APP_SRC(input), GST_APP_STREAM_TYPE_RANDOM_ACCESS);
    gst_app_src_set_size(GST_APP_SRC(input), (gint64)length);
    if (raw) g_signal_connect(pipeline, "deep-element-added", G_CALLBACK(decoder_added), output);
    if (gst_element_set_state(pipeline, GST_STATE_PLAYING) == GST_STATE_CHANGE_FAILURE) {
        diagnostic(error, capacity, "GStreamer could not start audio decoding");
        goto done;
    }
    unsigned idle = 0;
    for (;;) {
        GstSample *sample = gst_app_sink_try_pull_sample(GST_APP_SINK(output), 250 * GST_MSECOND);
        if (!sample) {
            GstMessage *fail = gst_bus_pop_filtered(bus, GST_MESSAGE_ERROR);
            if (fail) {
                gboolean unsupported = FALSE;
                gchar *message = rune_gst_playback_error(fail, &unsupported);
                diagnostic(error, capacity, message);
                g_free(message);
                if (unsupported) result = -1;
                gst_message_unref(fail);
                goto done;
            }
            if (gst_app_sink_is_eos(GST_APP_SINK(output))) break;
            if (++idle < 40) continue;
            diagnostic(error, capacity, "Audio decoder stalled");
            goto done;
        }
        idle = 0;
        GstCaps *caps = gst_sample_get_caps(sample);
        GstStructure *format = caps ? gst_caps_get_structure(caps, 0) : NULL;
        GstBuffer *buffer = gst_sample_get_buffer(sample);
        gint rate = 0, channels = 0;
        GstMapInfo mapped = GST_MAP_INFO_INIT;
        if (!format || !buffer || !gst_structure_get_int(format, "channels", &channels) ||
            !gst_structure_get_int(format, "rate", &rate) || !gst_buffer_map(buffer, &mapped, GST_MAP_READ)) {
            gst_sample_unref(sample);
            diagnostic(error, capacity, "Invalid decoded audio data");
            goto done;
        }
        int keep = !mapped.size || emit(context, (uint32_t)rate, (uint32_t)channels, mapped.data, mapped.size);
        gst_buffer_unmap(buffer, &mapped);
        gst_sample_unref(sample);
        if (!keep) goto done;
    }
    result = 1;
done:
    gst_element_set_state(pipeline, GST_STATE_NULL);
    gst_object_unref(input);
    gst_object_unref(output);
    gst_object_unref(bus);
    gst_object_unref(pipeline);
    return result;
}
#endif
