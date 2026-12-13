#pragma once
#include <gst/gst.h>
#include <string.h>

static const char *const rune_gst_plugin_hint =
    "Install GStreamer 1.0 runtime libraries and plugins "
    "(gst-plugins-base, gst-plugins-good, gst-plugins-bad, gst-libav).";

/* Caller owns the returned string. Never expose the full GStreamer debug text. */
static inline char *rune_gst_playback_error(GstMessage *message, gboolean *unsupported) {
    GError *detail = NULL;
    gchar *debug = NULL;
    gst_message_parse_error(message, &detail, &debug);
    const char *description = detail && detail->message ? detail->message : "GStreamer playback error";
    gchar *base = g_strndup(description, strcspn(description, "\r\n"));
    g_strstrip(base);
    if (!*base) {
        g_free(base);
        base = g_strdup("GStreamer playback error");
    }
    /* Debug dumps can include URI parameters and request headers. Only
     * extract the missing-plugin classification for diagnostics. */
    gchar *lower = debug ? g_ascii_strdown(debug, -1) : NULL;
    const gboolean missing = (detail && (g_error_matches(detail, GST_CORE_ERROR, GST_CORE_ERROR_MISSING_PLUGIN) ||
                                          g_error_matches(detail, GST_STREAM_ERROR, GST_STREAM_ERROR_CODEC_NOT_FOUND))) ||
                             (lower && strstr(lower, "missing") && strstr(lower, "plugin"));
    if (unsupported) *unsupported = missing;
    if (missing) {
        gchar *with_hint = g_strdup_printf("%s (missing GStreamer codec plugin). %s", base, rune_gst_plugin_hint);
        g_free(base);
        base = with_hint;
    }
    g_free(debug);
    g_free(lower);
    g_clear_error(&detail);
    return base;
}
