#if defined(__linux__) && !defined(__ANDROID__)
#include "CRuneMedia.h"
#include "GStreamerDiagnostics.h"
#include <gst/app/gstappsink.h>
#include <gst/app/gstappsrc.h>
#include <gst/video/video.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

struct RuneMedia {
    GstElement *player;
    GstAppSink *frames;
    GstElement *audio_sink;
    GstBus *bus;
    RuneMediaInfo info;
    gboolean mirror_input;
    gboolean playing;
    gboolean headless;
    gboolean scanning;
    gboolean seeking;
    gdouble requested_time;
    gboolean pending_paused_seek;
    gboolean waiting_for_video;
    gboolean wide_gamut;
    gint audio_streams;
    gint video_streams;
    gboolean ended;
    gboolean keyframe_only;
    gdouble rate;
    gdouble last_picture;
    gchar *failure;
};

static int fail(char *error, size_t capacity, const char *message) {
    if (error && capacity) g_strlcpy(error, message, capacity);
    return 0;
}

static int missing_element(char *error, size_t capacity, const char *name) {
    if (error && capacity)
        g_snprintf(error, capacity, "GStreamer element '%s' is missing. %s", name, rune_gst_plugin_hint);
    return 0;
}

/* Without a GLib main loop the host's pull/status calls also drain the bus. */
static int check_bus(RuneMedia *media, char *error, size_t capacity) {
    GstMessage *message;
    while ((message = gst_bus_pop(media->bus))) {
        if (GST_MESSAGE_TYPE(message) == GST_MESSAGE_EOS) {
            media->ended = TRUE;
            media->seeking = FALSE;
        }
        if (GST_MESSAGE_TYPE(message) == GST_MESSAGE_ASYNC_DONE) media->seeking = FALSE;
        if (GST_MESSAGE_TYPE(message) == GST_MESSAGE_STREAM_COLLECTION) {
            GstStreamCollection *streams = NULL;
            gst_message_parse_stream_collection(message, &streams);
            if (streams) {
                media->audio_streams = 0;
                media->video_streams = 0;
                for (guint i = 0; i < gst_stream_collection_get_size(streams); ++i) {
                    GstStreamType type = gst_stream_get_stream_type(gst_stream_collection_get_stream(streams, i));
                    if (type & GST_STREAM_TYPE_AUDIO) ++media->audio_streams;
                    if (type & GST_STREAM_TYPE_VIDEO) ++media->video_streams;
                }
                media->info.has_audio = media->audio_streams > 0;
                gst_object_unref(streams);
            }
        }
        if (GST_MESSAGE_TYPE(message) == GST_MESSAGE_DURATION_CHANGED) {
            gint64 duration;
            if (gst_element_query_duration(media->player, GST_FORMAT_TIME, &duration) && duration >= 0)
                media->info.duration = (double)duration / GST_SECOND;
        }
        if (GST_MESSAGE_TYPE(message) == GST_MESSAGE_ERROR && !media->failure)
            media->failure = rune_gst_playback_error(message, NULL);
        gst_message_unref(message);
    }
    return media->failure ? fail(error, capacity, media->failure) : 1;
}

void rune_media_close(RuneMedia *media) {
    if (!media) return;
    if (media->player) gst_element_set_state(media->player, GST_STATE_NULL);
    if (media->bus) gst_object_unref(media->bus);
    if (media->frames) gst_object_unref(media->frames);
    if (media->audio_sink) gst_object_unref(media->audio_sink);
    if (media->player) gst_object_unref(media->player);
    g_free(media->failure);
    g_free(media);
}

/* souphttpsrc copies http_proxy as an explicit proxy at construction. That
 * defeats the system resolver's no_proxy exclusions, including for loopback.
 * Clear only the per-source override on a matching host. Never mutate the
 * process environment or change other players' transport settings. */
static gboolean proxy_excluded(const char *url) {
    const char *list = g_getenv("no_proxy");
    if (!list) list = g_getenv("NO_PROXY");
    if (!list || !*list) return FALSE;
    GstUri *uri = gst_uri_from_string(url);
    if (!uri) return FALSE;
    const char *host = gst_uri_get_host(uri);
    const char *scheme = gst_uri_get_scheme(uri);
    gboolean excluded = FALSE;
    if (host && *host && scheme && (!g_ascii_strcasecmp(scheme, "http") ||
                                   !g_ascii_strcasecmp(scheme, "https"))) {
        guint port = gst_uri_get_port(uri);
        if (!port) port = !g_ascii_strcasecmp(scheme, "https") ? 443 : 80;
        const size_t host_size = strlen(host);
        char **rules = g_strsplit(list, ",", -1);
        for (char **item = rules; *item && !excluded; ++item) {
            char *rule = g_strstrip(*item);
            if (!strcmp(rule, "*")) {
                excluded = TRUE;
                break;
            }
            char *colon = strrchr(rule, ':');
            if (colon && (strchr(rule, ':') == colon || (colon > rule && colon[-1] == ']'))) {
                char *end = NULL;
                guint64 restricted = g_ascii_strtoull(colon + 1, &end, 10);
                if (*end || restricted != port) continue;
                *colon = 0;
            }
            if (g_str_has_prefix(rule, "[") && g_str_has_suffix(rule, "]")) {
                rule[strlen(rule) - 1] = 0;
                rule++;
            }
            if (*rule == '.') rule++;
            size_t n = strlen(rule);
            excluded = n && host_size >= n &&
                       (host_size == n || host[host_size - n - 1] == '.') &&
                       !g_ascii_strcasecmp(host + host_size - n, rule);
        }
        g_strfreev(rules);
    }
    gst_uri_unref(uri);
    return excluded;
}

typedef struct {
    GstUri *origin;
    GstStructure *headers;
} HttpSetup;

static void release_http_setup(gpointer data, GClosure *closure) {
    (void)closure;
    HttpSetup *setup = data;
    if (!setup) return;
    if (setup->origin) gst_uri_unref(setup->origin);
    if (setup->headers) gst_structure_free(setup->headers);
    g_free(setup);
}

static HttpSetup *http_setup_new(const char *url, const uint8_t *pairs, size_t length) {
    HttpSetup *setup = g_new0(HttpSetup, 1);
    setup->origin = gst_uri_from_string(url);
    setup->headers = gst_structure_new_empty("extra-headers");
    if (!setup->origin || !setup->headers || !pairs) goto failed;
    while (length) {
        const char *key = (const char *)pairs;
        const uint8_t *end = memchr(pairs, 0, length);
        if (!end || end == pairs || strpbrk(key, ":\r\n")) goto failed;
        length -= (size_t)(end - pairs) + 1;
        pairs = end + 1;
        const char *value = (const char *)pairs;
        end = memchr(pairs, 0, length);
        if (!end || strpbrk(value, "\r\n")) goto failed;
        gst_structure_set(setup->headers, key, G_TYPE_STRING, value, NULL);
        length -= (size_t)(end - pairs) + 1;
        pairs = end + 1;
    }
    return setup;
failed:
    release_http_setup(setup, NULL);
    return NULL;
}

static guint http_port(const GstUri *uri, const char *scheme) {
    guint port = gst_uri_get_port(uri);
    return port ? port : !g_ascii_strcasecmp(scheme, "https") ? 443 : 80;
}

static gboolean same_http_origin(const GstUri *lhs, const GstUri *rhs) {
    const char *a = gst_uri_get_scheme(lhs), *b = gst_uri_get_scheme(rhs);
    const char *ha = gst_uri_get_host(lhs), *hb = gst_uri_get_host(rhs);
    return a && b && ha && hb && (!g_ascii_strcasecmp(a, "http") || !g_ascii_strcasecmp(a, "https")) &&
           !g_ascii_strcasecmp(a, b) && !g_ascii_strcasecmp(ha, hb) && http_port(lhs, a) == http_port(rhs, b);
}

static void configure_http(GstElement *player, GstElement *source, gpointer data) {
    (void)player;
    HttpSetup *setup = data;
    GstElementFactory *factory = gst_element_get_factory(source);
    if (!factory || g_strcmp0(gst_plugin_feature_get_name(factory), "souphttpsrc")) return;
    char *url = NULL;
    g_object_get(source, "location", &url, NULL);
    if (url && proxy_excluded(url)) g_object_set(source, "proxy", NULL, NULL);
    if (setup && url && g_object_class_find_property(G_OBJECT_GET_CLASS(source), "automatic-redirect") &&
        g_object_class_find_property(G_OBJECT_GET_CLASS(source), "extra-headers")) {
        /* Only send credentials to the requested origin. Swift's bounded
         * redirect handler rebuilds the request after a redirect. */
        GstUri *target = gst_uri_from_string(url);
        if (target && same_http_origin(setup->origin, target))
            g_object_set(source, "automatic-redirect", FALSE, "extra-headers", setup->headers, NULL);
        if (target) gst_uri_unref(target);
    }
    g_free(url);
}

typedef struct {
    RuneMediaByteSource stream;
    GMutex lock;
    guint64 offset;
    guint64 generation;
} RuneAppSource;

static void release_setup(gpointer data, GClosure *closure) {
    (void)closure;
    RuneMediaByteSource *stream = data;
    stream->release(stream->context);
    g_free(stream);
}

static void release_feed(gpointer data) {
    RuneAppSource *feed = data;
    feed->stream.release(feed->stream.context);
    g_mutex_clear(&feed->lock);
    g_free(feed);
}

static gboolean seek_data(GstAppSrc *source, guint64 offset, gpointer data) {
    (void)source;
    RuneAppSource *feed = data;
    if (offset > feed->stream.length) return FALSE;
    g_mutex_lock(&feed->lock);
    feed->offset = offset;
    feed->generation++;
    g_mutex_unlock(&feed->lock);
    return TRUE;
}

static void need_data(GstAppSrc *source, guint requested, gpointer data) {
    RuneAppSource *feed = data;
    g_mutex_lock(&feed->lock);
    const guint64 start = feed->offset;
    const guint64 generation = feed->generation;
    g_mutex_unlock(&feed->lock);

    if (start >= feed->stream.length) {
        gst_app_src_end_of_stream(source);
        return;
    }
    const guint chunk = requested == 0 || requested == G_MAXUINT ? 64 * 1024 : MIN(requested, 256u * 1024u);
    const gsize count = (gsize)MIN((guint64)chunk, feed->stream.length - start);
    GstBuffer *buffer = gst_buffer_new_allocate(NULL, count, NULL);
    GstMapInfo map;
    if (!buffer || !gst_buffer_map(buffer, &map, GST_MAP_WRITE)) {
        if (buffer) gst_buffer_unref(buffer);
        GST_ELEMENT_ERROR(source, RESOURCE, NO_SPACE_LEFT, ("cannot allocate a media stream block"), (NULL));
        gst_app_src_end_of_stream(source);
        return;
    }
    gsize filled = 0;
    while (filled < count) {
        int64_t got = feed->stream.read_at(feed->stream.context, start + filled, map.data + filled, count - filled);
        if (got <= 0 || (guint64)got > count - filled) break;
        filled += (gsize)got;
    }
    gst_buffer_unmap(buffer, &map);
    g_mutex_lock(&feed->lock);
    gboolean superseded = generation != feed->generation;
    if (!superseded) feed->offset += filled;
    g_mutex_unlock(&feed->lock);
    if (superseded || filled != count) {
        gst_buffer_unref(buffer);
        if (!superseded) {
            GST_ELEMENT_ERROR(source, RESOURCE, READ, ("cannot read the media stream"), (NULL));
            gst_app_src_end_of_stream(source);
        }
        return;
    }
    GST_BUFFER_OFFSET(buffer) = start;
    GST_BUFFER_OFFSET_END(buffer) = start + count;
    gst_app_src_push_buffer(source, buffer); /* takes ownership, including on flushing */
}

static void configure_appsrc(GstElement *player, GstElement *source, gpointer data) {
    (void)player;
    if (!GST_IS_APP_SRC(source)) return;
    RuneMediaByteSource *stream = data;
    RuneAppSource *feed = g_new0(RuneAppSource, 1);
    feed->stream = *stream;
    feed->stream.retain(feed->stream.context);
    g_mutex_init(&feed->lock);
    GstAppSrc *appsrc = GST_APP_SRC(source);
    gst_app_src_set_size(appsrc, stream->length > G_MAXINT64 ? -1 : (gint64)stream->length);
    gst_app_src_set_stream_type(appsrc, GST_APP_STREAM_TYPE_RANDOM_ACCESS);
    gst_app_src_set_max_bytes(appsrc, 256u * 1024u);
    g_object_set(appsrc, "format", GST_FORMAT_BYTES, "emit-signals", FALSE, NULL);
    GstAppSrcCallbacks callbacks = { .need_data = need_data, .seek_data = seek_data };
    gst_app_src_set_callbacks(appsrc, &callbacks, feed, release_feed);
}

static gint video_rotation(GstElement *player, gboolean *mirror) {
    GstTagList *tags = NULL;
    gint track = 0;
    g_object_get(player, "current-video", &track, NULL);
    g_signal_emit_by_name(player, "get-video-tags", track, &tags);
    gchar *name = NULL;
    if (tags) {
        gst_tag_list_get_string(tags, GST_TAG_IMAGE_ORIENTATION, &name);
        gst_tag_list_unref(tags);
    }
    *mirror = name && g_str_has_prefix(name, "flip-");
    const gchar *turn = *mirror ? name + strlen("flip-") : name;
    gint rotation = 0;
    if (g_strcmp0(turn, "rotate-90") == 0) rotation = 90;
    else if (g_strcmp0(turn, "rotate-180") == 0) rotation = 180;
    else if (g_strcmp0(turn, "rotate-270") == 0) rotation = 270;
    g_free(name);
    return rotation;
}

static gboolean wide_gamut(const GstVideoInfo *video) {
    switch (video->colorimetry.primaries) {
    case GST_VIDEO_COLOR_PRIMARIES_BT2020:
#if GST_CHECK_VERSION(1, 16, 0)
    case GST_VIDEO_COLOR_PRIMARIES_SMPTERP431:
    case GST_VIDEO_COLOR_PRIMARIES_SMPTEEG432:
#endif
        return TRUE;
    default: return FALSE;
    }
}

static gboolean video_info(RuneMedia *media) {
    GstPad *pad = gst_element_get_static_pad(GST_ELEMENT(media->frames), "sink");
    GstCaps *caps = gst_pad_get_current_caps(pad);
    gst_object_unref(pad);
    if (!caps) return FALSE;
    GstVideoInfo video;
    gboolean usable = gst_video_info_from_caps(&video, caps);
    gst_caps_unref(caps);
    if (!usable || video.width <= 0 || video.height <= 0 ||
        video.width > 16384 || video.height > 16384) return FALSE;
    media->wide_gamut = wide_gamut(&video);
    media->info.width = (uint32_t)video.width;
    media->info.height = (uint32_t)video.height;
    if (video.fps_n > 0 && video.fps_d > 0)
        media->info.frame_duration = (double)video.fps_d / video.fps_n;
    media->info.rotation_clockwise = video_rotation(media->player, &media->mirror_input);
    return TRUE;
}

RuneMedia *rune_media_open(const char *uri, int audio_only, int headless,
                          RuneMediaInfo *info, char *error, size_t capacity) {
    return rune_gst_open(uri, NULL, NULL, 0, audio_only, headless, 1, info, error, capacity);
}

/* Header bytes contain repeated NUL-terminated name and value pairs. */
RuneMedia *rune_gst_open(const char *uri, const RuneMediaByteSource *stream,
                         const uint8_t *headers, size_t headers_length,
                         int audio_only, int headless, int packed_rgb,
                         RuneMediaInfo *info, char *error, size_t capacity) {
    GError *init_error = NULL;
    if (stream && (!stream->context || !stream->read_at || !stream->retain || !stream->release || !stream->length)) {
        fail(error, capacity, "Invalid media byte stream");
        return NULL;
    }
    if (stream) uri = "appsrc://";
    if (!uri || !info) {
        fail(error, capacity, "Missing media URI or metadata destination");
        return NULL;
    }
    if (!gst_init_check(NULL, NULL, &init_error)) {
        fail(error, capacity, init_error ? init_error->message : "GStreamer initialization failed");
        g_clear_error(&init_error);
        return NULL;
    }
    RuneMedia *media = g_new0(RuneMedia, 1);
    media->headless = headless != 0;
    media->rate = 1;
    media->last_picture = -1;
    media->info.duration = -1;
    media->player = gst_element_factory_make("playbin", NULL);
    if (!media->player) media->player = gst_element_factory_make("playbin3", NULL);
    if (!media->player) {
        missing_element(error, capacity, "playbin");
        goto failed;
    }
    gst_object_ref_sink(media->player);
    if (stream) {
        RuneMediaByteSource *provider = g_new(RuneMediaByteSource, 1);
        *provider = *stream;
        provider->retain(provider->context);
        g_signal_connect_data(media->player, "source-setup", G_CALLBACK(configure_appsrc), provider,
                              release_setup, 0);
    } else {
        HttpSetup *setup = headers_length ? http_setup_new(uri, headers, headers_length) : NULL;
        if (headers_length && !setup) {
            fail(error, capacity, "GStreamer received invalid HTTP headers");
            goto failed;
        }
        g_signal_connect_data(media->player, "source-setup", G_CALLBACK(configure_http), setup,
                              release_http_setup, 0);
    }
    media->bus = gst_element_get_bus(media->player);
    GstElement *sink = gst_element_factory_make("appsink", NULL);
    if (!sink) {
        missing_element(error, capacity, "appsink");
        goto failed;
    }
    media->frames = GST_APP_SINK(gst_object_ref_sink(sink));
    GstCaps *caps = gst_caps_from_string(packed_rgb
        ? "video/x-raw,format=(string)BGRA" : "video/x-raw,format=(string){NV12,BGRA,RGBA}");
    gst_app_sink_set_caps(media->frames, caps);
    gst_caps_unref(caps);
    /* Latest-frame delivery stays bounded when a window is occluded or minimized. */
    g_object_set(sink, "max-buffers", headless ? 1u : 2u, "sync", !headless, "drop", !headless, "wait-on-eos", FALSE,
                 "enable-last-sample", FALSE, NULL);
    g_object_set(media->player, "video-sink", sink, "uri", uri, NULL);
    {
        GstElement *sound = headless ? NULL : gst_element_factory_make("autoaudiosink", NULL);
        if (!sound) sound = gst_element_factory_make("fakesink", NULL);
        if (!sound) {
            missing_element(error, capacity, "fakesink");
            goto failed;
        }
        gst_object_ref_sink(sound);
        g_object_set(sound, "sync", !headless, NULL);
        g_object_set(media->player, "audio-sink", sound, NULL);
        if (headless) gst_object_unref(sound);
        else media->audio_sink = sound;
    }
    /* GstPlayFlags registers its names with the flags property. */
    GParamSpec *spec = g_object_class_find_property(G_OBJECT_GET_CLASS(media->player), "flags");
    if (spec && G_IS_PARAM_SPEC_FLAGS(spec)) {
        GFlagsClass *flags_type = G_PARAM_SPEC_FLAGS(spec)->flags_class;
        const GFlagsValue *text = g_flags_get_value_by_nick(flags_type, "text");
        const GFlagsValue *video = g_flags_get_value_by_nick(flags_type, "video");
        guint flags = 0;
        g_object_get(media->player, "flags", &flags, NULL);
        if (text) flags &= ~text->value;
        if (audio_only && video) flags &= ~video->value;
        g_object_set(media->player, "flags", flags, NULL);
    }

    GstStateChangeReturn state = gst_element_set_state(media->player, GST_STATE_PAUSED);
    if (state == GST_STATE_CHANGE_ASYNC)
        state = gst_element_get_state(media->player, NULL, NULL, 10 * GST_SECOND);
    if (!check_bus(media, error, capacity)) goto failed;
    if (state == GST_STATE_CHANGE_FAILURE || state == GST_STATE_CHANGE_ASYNC) {
        fail(error, capacity, state == GST_STATE_CHANGE_ASYNC
             ? "Timed out waiting for GStreamer to preroll media"
             : "GStreamer could not open a playable media stream");
        goto failed;
    }
    if (g_object_class_find_property(G_OBJECT_GET_CLASS(media->player), "n-audio"))
        g_object_get(media->player, "n-audio", &media->audio_streams, "n-video", &media->video_streams, NULL);
    media->info.has_audio = media->audio_streams > 0;
    if (state == GST_STATE_CHANGE_NO_PREROLL && !headless) {
        /* A live RTSP/UDP source negotiates formats only while playing. */
        media->waiting_for_video = !audio_only && !video_info(media);
        if (audio_only) media->info.has_audio = TRUE;
    } else if (!audio_only && media->video_streams > 0) {
        if (!video_info(media)) {
            fail(error, capacity, "Video has no supported raw output dimensions");
            goto failed;
        }
    } else if (!media->info.has_audio) {
        fail(error, capacity, audio_only ? "Media has no playable audio track" : "Media has no playable video track");
        goto failed;
    }
    gint64 duration = GST_CLOCK_TIME_NONE;
    if (gst_element_query_duration(media->player, GST_FORMAT_TIME, &duration) && duration >= 0)
        media->info.duration = (double)duration / GST_SECOND;
    *info = media->info;
    return media;

failed:
    rune_media_close(media);
    return NULL;
}

static gboolean perform_seek(RuneMedia *media, double seconds, double rate, gboolean before,
                             char *error, size_t capacity) {
    if (!isfinite(seconds) || seconds < 0 || seconds >= (double)G_MAXINT64 / GST_SECOND)
        return fail(error, capacity, "Media seek time is outside the supported range");
    gint64 position = (gint64)(seconds * GST_SECOND + 0.5);
    GstSeekFlags flags = GST_SEEK_FLAG_FLUSH;
    if (before) flags |= GST_SEEK_FLAG_KEY_UNIT | GST_SEEK_FLAG_SNAP_BEFORE;
    else flags |= media->keyframe_only ? GST_SEEK_FLAG_KEY_UNIT | GST_SEEK_FLAG_SNAP_NEAREST : GST_SEEK_FLAG_ACCURATE;
    if (!gst_element_seek(media->player, rate, GST_FORMAT_TIME, flags,
                          GST_SEEK_TYPE_SET, position, GST_SEEK_TYPE_NONE, GST_CLOCK_TIME_NONE))
        return fail(error, capacity, "GStreamer could not seek this stream");
    media->ended = FALSE;
    media->requested_time = seconds;
    media->seeking = TRUE;
    media->rate = rate;
    return TRUE;
}

void rune_gst_current_info(const RuneMedia *media, RuneMediaInfo *info) {
    if (media && info) *info = media->info;
}

int rune_gst_waiting_for_video(const RuneMedia *media) {
    return media && media->waiting_for_video;
}

int rune_gst_is_wide_gamut(const RuneMedia *media) {
    return media && media->wide_gamut;
}

int rune_gst_seeking(const RuneMedia *media) {
    return media && media->seeking;
}

int rune_gst_seek_before(RuneMedia *media, double seconds, char *error, size_t capacity) {
    if (!media || !media->headless || !media->info.width)
        return fail(error, capacity, "A GStreamer scan needs a headless video reader");
    if (!check_bus(media, error, capacity)) return 0;
    if (media->info.duration > 0)
        seconds = MIN(seconds, MAX(0.0, media->info.duration - 0.000001));
    if (!perform_seek(media, seconds, 1, TRUE, error, capacity)) return 0;
    media->pending_paused_seek = TRUE;
    return 1;
}

int rune_gst_scan(RuneMedia *media, int active, char *error, size_t capacity) {
    if (!media || !media->headless || !media->info.width)
        return fail(error, capacity, "A GStreamer scan needs a headless video reader");
    if (!check_bus(media, error, capacity)) return 0;
    const GstState goal = active ? GST_STATE_PLAYING : GST_STATE_PAUSED;
    if (gst_element_set_state(media->player, goal) == GST_STATE_CHANGE_FAILURE)
        return check_bus(media, error, capacity) ? fail(error, capacity, "GStreamer could not scan the video") : 0;
    media->scanning = !!active;
    return 1;
}

void rune_media_set_keyframe_only(RuneMedia *media, int keyframe_only) {
    if (media) media->keyframe_only = keyframe_only != 0;
}

double rune_media_last_picture_time(const RuneMedia *media) {
    return media ? media->last_picture : -1;
}

/* Locate the map containing the start of this plane. One map can hold
 * several planes. GstVideoMeta is allowed to provide a negative stride. */
static gboolean describe_plane(const GstVideoFrame *frame, guint index, RuneGstPlane *plane) {
    const guint8 *data = GST_VIDEO_FRAME_PLANE_DATA(frame, index);
    const uintptr_t address = (uintptr_t)data;
    for (guint i = 0; i < GST_VIDEO_MAX_PLANES; ++i) {
        const GstMapInfo *map = &frame->map[i];
        if (!map->data || address < (uintptr_t)map->data) continue;
        uintptr_t offset = address - (uintptr_t)map->data;
        if (offset >= map->size) continue;
        *plane = (RuneGstPlane) {
            .base = map->data,
            .length = map->size,
            .offset = (size_t)offset,
            .stride = GST_VIDEO_FRAME_PLANE_STRIDE(frame, index)
        };
        return TRUE;
    }
    return FALSE;
}

typedef struct {
    uint8_t *bytes;
    size_t capacity;
} PackedBuffer;

/* Preserve the original packed-BGRA C ABI for clients of rune_media_open. */
static int packed_picture(void *context, const RuneGstPicture *picture) {
    PackedBuffer *dst = context;
    const RuneGstPlane *p = &picture->primary;
    const size_t row_bytes = (size_t)picture->width * 4;
    if (strcmp(picture->format, "BGRA") || dst->capacity < row_bytes * picture->height ||
        llabs((long long)p->stride) < (long long)row_bytes || p->length < row_bytes) return 0;
    for (uint32_t y = 0; y < picture->height; ++y) {
        const int64_t offset = (int64_t)p->offset + (int64_t)y * p->stride;
        if (offset < 0 || (size_t)offset > p->length - row_bytes) return 0;
        const uint8_t *src = p->base + offset;
        uint8_t *row = dst->bytes + y * row_bytes;
        if (picture->mirrored) {
            for (uint32_t x = 0; x < picture->width; ++x)
                memcpy(row + 4 * x, src + row_bytes - 4 * (x + 1), 4);
        } else {
            memcpy(row, src, row_bytes);
        }
    }
    return 1;
}

int rune_media_frame(RuneMedia *media, double seconds, uint8_t *pixels, size_t length,
                     char *error, size_t capacity) {
    PackedBuffer dst = { pixels, length };
    return rune_gst_frame(media, seconds, pixels ? packed_picture : NULL, &dst, error, capacity);
}

int rune_gst_frame(RuneMedia *media, double seconds, RuneGstPictureSink sink, void *context,
                   char *error, size_t capacity) {
    if (!media || !sink || !isfinite(seconds)) {
        fail(error, capacity, "Invalid media frame request");
        return -1;
    }
    if (!check_bus(media, error, capacity)) return -1;
    if (!media->waiting_for_video && (!media->info.width || !media->info.height)) return 0;
    GstSample *sample = NULL;
    if (seconds >= 0) {
        if (media->info.duration > 0)
            seconds = MIN(seconds, MAX(0.0, media->info.duration - 0.000001));
        if (!perform_seek(media, seconds, media->rate, FALSE, error, capacity)) return -1;
        sample = gst_app_sink_try_pull_preroll(media->frames, 5 * GST_SECOND);
    } else if (media->scanning || media->playing) {
        sample = gst_app_sink_try_pull_sample(media->frames, media->scanning ? 250 * GST_MSECOND : 0);
    } else {
        /* A flushing seek returns before the new paused frame has arrived. */
        sample = gst_app_sink_try_pull_preroll(media->frames, media->pending_paused_seek ? 5 * GST_SECOND : 0);
        media->pending_paused_seek = FALSE;
    }
    if (!sample) return check_bus(media, error, capacity) ? 0 : -1;
    GstVideoInfo video;
    GstVideoFrame frame = {0};
    GstCaps *caps = gst_sample_get_caps(sample);
    GstBuffer *buffer = gst_sample_get_buffer(sample);
    gboolean mapped = caps && buffer && gst_video_info_from_caps(&video, caps) &&
        video.width > 0 && video.height > 0 && video.width <= 16384 && video.height <= 16384 &&
        gst_video_frame_map(&frame, &video, buffer, GST_MAP_READ);
    if (!mapped) {
        gst_sample_unref(sample);
        fail(error, capacity, "GStreamer delivered an incompatible video sample");
        return -1;
    }
    /* GstVideoInfo resolves stream defaults (including BT.601 on untagged SD
     * video) before the negotiated caps are converted to a Rune frame. */
    /* Normalize the GStreamer enum values whose indices differ from the
     * Rune numeric colorimetry tuple. This includes BT.601 versus HLG. */
    GstVideoColorimetry color = video.colorimetry;
    unsigned transfer = color.transfer;
    unsigned gamut = color.primaries;
    switch (color.transfer) {
    case GST_VIDEO_TRANSFER_SMPTE240M: transfer = 5; break;
    case GST_VIDEO_TRANSFER_SRGB: transfer = 6; break;
#if GST_CHECK_VERSION(1, 18, 0)
    case GST_VIDEO_TRANSFER_BT601: transfer = 15; break;
    case GST_VIDEO_TRANSFER_ARIB_STD_B67: transfer = 16; break;
#endif
    default: break;
    }
#if GST_CHECK_VERSION(1, 16, 0)
    if (color.primaries >= GST_VIDEO_COLOR_PRIMARIES_SMPTEST428 &&
        color.primaries <= GST_VIDEO_COLOR_PRIMARIES_SMPTEEG432) gamut = 10;
    else if (color.primaries == GST_VIDEO_COLOR_PRIMARIES_EBU3213) gamut = 0;
#endif
    gchar colorimetry[48];
    g_snprintf(colorimetry, sizeof(colorimetry), "%u:%u:%u:%u",
               (unsigned)color.range, (unsigned)color.matrix, transfer, gamut);
    RuneGstPicture picture = {
        .width = (uint32_t)video.width, .height = (uint32_t)video.height,
        .format = gst_video_format_to_string(GST_VIDEO_INFO_FORMAT(&video)),
        .colorimetry = colorimetry,
        .mirrored = media->mirror_input
    };
    const gboolean valid = picture.format && describe_plane(&frame, 0, &picture.primary) &&
        (GST_VIDEO_INFO_FORMAT(&video) != GST_VIDEO_FORMAT_NV12 || describe_plane(&frame, 1, &picture.chroma));
    const gboolean accepted = valid && sink(context, &picture);
    if (!accepted) {
        gst_video_frame_unmap(&frame);
        gst_sample_unref(sample);
        fail(error, capacity, "Cannot unpack the negotiated GStreamer video planes");
        return -1;
    }
    media->waiting_for_video = FALSE;
    media->wide_gamut = wide_gamut(&video);
    media->info.width = picture.width;
    media->info.height = picture.height;
    if (video.fps_n > 0 && video.fps_d > 0)
        media->info.frame_duration = (double)video.fps_d / video.fps_n;
    GstClockTime pts = GST_BUFFER_PTS(buffer);
    const GstSegment *segment = gst_sample_get_segment(sample);
    if (GST_CLOCK_TIME_IS_VALID(pts) && segment && segment->format == GST_FORMAT_TIME) {
        GstClockTime stream_time = gst_segment_to_stream_time(segment, GST_FORMAT_TIME, pts);
        if (GST_CLOCK_TIME_IS_VALID(stream_time)) pts = stream_time;
    }
    media->seeking = FALSE;
    media->last_picture = GST_CLOCK_TIME_IS_VALID(pts) ? (double)pts / GST_SECOND : -1;
    gst_video_frame_unmap(&frame);
    gst_sample_unref(sample);
    return 1;
}

static gboolean is_fake_sink(GstElement *element) {
    GstElementFactory *factory = gst_element_get_factory(element);
    return factory && g_str_equal(gst_plugin_feature_get_name(GST_PLUGIN_FEATURE(factory)), "fakesink");
}

/* autoaudiosink falls back to fakesink when it cannot open any device.
 * Muted video can still render, but audible playback must name the failure. */
static gboolean audio_unavailable(GstElement *sink) {
    if (!GST_IS_BIN(sink)) return is_fake_sink(sink);
    GstIterator *children = gst_bin_iterate_recurse(GST_BIN(sink));
    GValue item = G_VALUE_INIT;
    gboolean found = FALSE;
    GstIteratorResult result;
    while ((result = gst_iterator_next(children, &item)) == GST_ITERATOR_OK ||
           result == GST_ITERATOR_RESYNC) {
        if (result == GST_ITERATOR_RESYNC) {
            gst_iterator_resync(children);
            continue;
        }
        found = is_fake_sink(g_value_get_object(&item));
        g_value_reset(&item);
        if (found) break;
    }
    if (G_VALUE_TYPE(&item)) g_value_unset(&item);
    gst_iterator_free(children);
    return found;
}

int rune_media_transport(RuneMedia *media, int playing, double seek_seconds,
                         double rate, double volume, int muted, char *error, size_t capacity) {
    if (!media || !isfinite(rate) || rate <= 0 || !isfinite(seek_seconds) || !isfinite(volume))
        return fail(error, capacity, "Invalid media transport request");
    if (!check_bus(media, error, capacity)) return 0;
    if (playing && !muted && volume > 0 && media->info.has_audio &&
        media->audio_sink && audio_unavailable(media->audio_sink))
        return fail(error, capacity, "GStreamer could not open a Linux audio output device");
    if (seek_seconds >= 0 || rate != media->rate) {
        if (seek_seconds < 0) {
            gint64 time = 0;
            if (!gst_element_query_position(media->player, GST_FORMAT_TIME, &time) || time < 0)
                return fail(error, capacity, "GStreamer could not read the playback position");
            seek_seconds = (double)time / GST_SECOND;
        }
        if (!playing && media->info.width && media->info.duration > 0)
            seek_seconds = MIN(seek_seconds, MAX(0.0, media->info.duration - 0.000001));
        if (!perform_seek(media, seek_seconds, rate, FALSE, error, capacity)) return 0;
    }
    g_object_set(media->player, "volume", CLAMP(volume, 0.0, 1.0), "mute", (gboolean)!!muted, NULL);
    GstState state = playing ? GST_STATE_PLAYING : GST_STATE_PAUSED;
    if (gst_element_set_state(media->player, state) == GST_STATE_CHANGE_FAILURE)
        return check_bus(media, error, capacity) ? fail(error, capacity, "GStreamer rejected playback state") : 0;
    media->playing = !!playing;
    media->pending_paused_seek = !playing && seek_seconds >= 0;
    return 1;
}

int rune_media_status(RuneMedia *media, double *seconds, int *ended, char *error, size_t capacity) {
    if (!media || !seconds || !ended) return fail(error, capacity, "Invalid media status request");
    if (!check_bus(media, error, capacity)) return 0;
    gint64 position = 0;
    if (media->seeking)
        *seconds = media->requested_time;
    else if (gst_element_query_position(media->player, GST_FORMAT_TIME, &position) && position >= 0)
        *seconds = (double)position / GST_SECOND;
    else
        *seconds = media->ended ? MAX(0.0, media->info.duration) : 0.0;
    *ended = media->ended;
    return 1;
}
#endif
