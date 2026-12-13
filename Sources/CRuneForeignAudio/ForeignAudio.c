#include "CRuneForeignAudio.h"

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/error.h>
#include <libavutil/intreadwrite.h>
#include <libswresample/swresample.h>

typedef struct {
    const uint8_t *data;
    int64_t length;
    int64_t position;
} Input;

static int read_bytes(void *opaque, uint8_t *dst, int count) {
    Input *in = opaque;
    if (count <= 0) return AVERROR(EINVAL);
    if (in->position >= in->length) return AVERROR_EOF;
    int64_t remaining = in->length - in->position;
    if (remaining < count) count = (int)remaining;
    memcpy(dst, in->data + in->position, (size_t)count);
    in->position += count;
    return count;
}

static int64_t seek_bytes(void *opaque, int64_t offset, int whence) {
    Input *in = opaque;
    int64_t base;
    switch (whence & ~AVSEEK_FORCE) {
    case AVSEEK_SIZE: return in->length;
    case SEEK_SET: base = 0; break;
    case SEEK_CUR: base = in->position; break;
    case SEEK_END: base = in->length; break;
    default: return AVERROR(EINVAL);
    }
    if (offset < -base || offset > in->length - base) return AVERROR(EINVAL);
    in->position = base + offset;
    return in->position;
}

static int deny_external_io(AVFormatContext *format, AVIOContext **io, const char *url, int flags,
                            AVDictionary **options) {
    (void)format; (void)io; (void)url; (void)flags; (void)options;
    return AVERROR(EPERM);
}

typedef struct {
    RuneForeignAudioPCM callback;
    RuneForeignClipPCM clip;
    uint16_t *opus_pre_skip;
    void *context;
    struct SwrContext *convert;
    enum AVSampleFormat format;
    AVChannelLayout layout;
    int rate;
    void *samples;
    unsigned capacity;
    int wrote;
    int opus;
} Output;

static int deliver_pcm(Output *out, AVFrame *frame) {
    const int channels = frame->ch_layout.nb_channels;
    if (frame->sample_rate <= 0 || frame->sample_rate > 384000 ||
        channels < 1 || channels > 32 || frame->nb_samples < 1 ||
        frame->nb_samples > (1 << 20) / channels) return AVERROR_INVALIDDATA;

    if (!out->convert) {
        out->rate = frame->sample_rate;
        out->format = (enum AVSampleFormat)frame->format;
        int status = av_channel_layout_copy(&out->layout, &frame->ch_layout);
        if (status < 0) return status;
        enum AVSampleFormat target = out->clip ? AV_SAMPLE_FMT_FLT : AV_SAMPLE_FMT_S16;
        status = swr_alloc_set_opts2(&out->convert, &out->layout, target, out->rate,
                                     &out->layout, out->format, out->rate, 0, NULL);
        if (status < 0) return status;
        status = swr_init(out->convert);
        if (status < 0) return status;
    } else if (out->rate != frame->sample_rate || out->format != frame->format ||
               av_channel_layout_compare(&out->layout, &frame->ch_layout) != 0) {
        return AVERROR_INVALIDDATA;
    }

    // No resampling. A single output block holds this complete decoded frame.
    const size_t n = (size_t)frame->nb_samples * channels;
    av_fast_malloc(&out->samples, &out->capacity, n * (out->clip ? sizeof(float) : sizeof(int16_t)));
    if (!out->samples) return AVERROR(ENOMEM);
    uint8_t *samples[] = { (uint8_t *)out->samples };
    int frames = swr_convert(out->convert, samples, frame->nb_samples,
                             (const uint8_t **)frame->extended_data, frame->nb_samples);
    if (frames < 0) return frames;
    if (frames != frame->nb_samples) return AVERROR_INVALIDDATA;
    if (out->clip) {
        // The initial Vorbis block primes the overlap window. FFmpeg
        // exposes it as leading skip-samples in manual mode. It is not
        // part of the raw clip, even with trimming disabled.
        size_t offset = 0;
        if (!out->opus && !out->wrote) {
            const AVFrameSideData *skip = av_frame_get_side_data(frame, AV_FRAME_DATA_SKIP_SAMPLES);
            if (skip && skip->size >= 4) {
                uint32_t frames = AV_RL32(skip->data);
                if (frames >= (uint32_t)frame->nb_samples) return 0;
                offset = (size_t)frames * channels;
            }
        }
        if (!out->clip(out->context, (uint32_t)out->rate, (uint32_t)channels,
                       (const float *)out->samples + offset, n - offset)) {
            return AVERROR_EXIT;
        }
    } else if (!out->callback(out->context, (uint32_t)out->rate, (uint32_t)channels, out->samples, n)) {
        return AVERROR_EXIT;
    }
    out->wrote = 1;
    return 0;
}

static int consume_packet(AVCodecContext *decoder, AVPacket *packet, AVFrame *frame, Output *output) {
    int status = avcodec_send_packet(decoder, packet);
    if (status < 0) return status;
    for (;;) {
        status = avcodec_receive_frame(decoder, frame);
        if (status == AVERROR(EAGAIN) || status == AVERROR_EOF) return 0;
        if (status < 0) return status;
        status = deliver_pcm(output, frame);
        av_frame_unref(frame);
        if (status < 0) return status;
    }
}

static int decode_audio(const uint8_t *data, size_t count, Output output,
                        char *error, size_t error_capacity) {
    int status = AVERROR_INVALIDDATA;
    Input input = {0};
    AVFormatContext *format = NULL;
    AVIOContext *io = NULL;
    AVCodecContext *decoder = NULL;
    AVFrame *frame = NULL;
    AVPacket *packet = NULL;
    const char *reason = "expected an Ogg, WebM or Matroska stream";
    if (!data || (!output.callback && !(output.clip && output.opus_pre_skip)) ||
        count < 4 || count > INT64_MAX) goto cleanup;

    // Restrict both probing and nested I/O. The compressed source is the
    // only authority supplied by the caller, even for an untrusted stream.
    const char *name = !memcmp(data, "OggS", 4) ? "ogg" :
                       !memcmp(data, "\x1a\x45\xdf\xa3", 4) ? "matroska" : NULL;
    if (!name) goto cleanup;
    const AVInputFormat *demuxer = av_find_input_format(name);
    if (!demuxer) {
        reason = "FFmpeg is missing the required demuxer";
        goto cleanup;
    }
    reason = NULL;
    input.data = data;
    input.length = (int64_t)count;
    status = AVERROR(ENOMEM);
    format = avformat_alloc_context();
    if (!format) goto cleanup;
    uint8_t *scratch = av_malloc(32768);
    if (!scratch) goto cleanup;
    io = avio_alloc_context(scratch, 32768, 0, &input, read_bytes, NULL, seek_bytes);
    if (!io) {
        av_free(scratch);
        goto cleanup;
    }
    format->pb = io;
    format->flags |= AVFMT_FLAG_CUSTOM_IO;
    format->io_open = deny_external_io;
    format->max_streams = 256;
    status = avformat_open_input(&format, NULL, demuxer, NULL);
    if (status < 0) goto cleanup;

    AVStream *stream = NULL;
    for (unsigned i = 0; i < format->nb_streams; i++) {
        AVStream *candidate = format->streams[i];
        enum AVCodecID codec = candidate->codecpar->codec_id;
        if (candidate->codecpar->codec_type == AVMEDIA_TYPE_AUDIO &&
            (codec == AV_CODEC_ID_VORBIS || codec == AV_CODEC_ID_OPUS)) {
            stream = candidate;
            break;
        }
    }
    if (!stream) {
        status = AVERROR_STREAM_NOT_FOUND;
        reason = "no Vorbis or Opus audio track";
        goto cleanup;
    }
    // Prefer the reference decoder for Opus clips when FFmpeg includes it.
    const AVCodec *codec = output.clip && stream->codecpar->codec_id == AV_CODEC_ID_OPUS
                         ? avcodec_find_decoder_by_name("libopus") : NULL;
    if (!codec) codec = avcodec_find_decoder(stream->codecpar->codec_id);
    if (!codec) { status = AVERROR_DECODER_NOT_FOUND; goto cleanup; }
    decoder = avcodec_alloc_context3(codec);
    frame = av_frame_alloc();
    packet = av_packet_alloc();
    if (!decoder || !frame || !packet) { status = AVERROR(ENOMEM); goto cleanup; }
    status = avcodec_parameters_to_context(decoder, stream->codecpar);
    if (status < 0) goto cleanup;
    if (output.clip) {
        // Preserve raw packets for AudioTrim.none and let AudioClip report
        // the number of frames removed in automatic mode.
        decoder->flags2 |= AV_CODEC_FLAG2_SKIP_MANUAL;
        output.opus = stream->codecpar->codec_id == AV_CODEC_ID_OPUS;
        if (output.opus) {
            const uint8_t *head = stream->codecpar->extradata;
            if (!head || stream->codecpar->extradata_size < 19 || memcmp(head, "OpusHead", 8) ||
                head[9] < 1 || head[9] > 2) {
                status = AVERROR_INVALIDDATA;
                reason = "expected a mono or stereo OpusHead";
                goto cleanup;
            }
            decoder->request_sample_fmt = AV_SAMPLE_FMT_FLT;
            *output.opus_pre_skip = AV_RL16(head + 10);
        }
    }
    decoder->pkt_timebase = stream->time_base;
    decoder->max_samples = 1 << 20;
    decoder->thread_count = 1;
    status = avcodec_open2(decoder, codec, NULL);
    if (status < 0) goto cleanup;

    // Packet skip-samples side data carries Opus pre-skip and discard padding.
    while ((status = av_read_frame(format, packet)) >= 0) {
        if (packet->stream_index == stream->index) {
            status = consume_packet(decoder, packet, frame, &output);
        }
        av_packet_unref(packet);
        if (status < 0) goto cleanup;
    }
    if (status != AVERROR_EOF) goto cleanup;
    status = consume_packet(decoder, NULL, frame, &output);
    if (!output.wrote && status >= 0) {
        status = AVERROR_INVALIDDATA;
        reason = "no audio decoded";
    }

cleanup:
    if (status < 0 && error && error_capacity) {
        if (reason) snprintf(error, error_capacity, "%s", reason);
        else av_strerror(status, error, error_capacity);
    }
    av_free(output.samples);
    swr_free(&output.convert);
    av_channel_layout_uninit(&output.layout);
    av_packet_free(&packet);
    av_frame_free(&frame);
    avcodec_free_context(&decoder);
    avformat_close_input(&format);
    if (io) av_freep(&io->buffer);
    avio_context_free(&io);
    return status >= 0 ? 1 : 0;
}

int rune_foreign_audio_decode(const uint8_t *data, size_t count,
                              RuneForeignAudioPCM callback, void *context,
                              char *error, size_t error_capacity) {
    Output output = { .callback = callback, .context = context };
    return decode_audio(data, count, output, error, error_capacity);
}

int rune_foreign_audio_decode_clip(const uint8_t *data, size_t count,
                                   RuneForeignClipPCM callback, void *context,
                                   uint16_t *opus_pre_skip, char *error, size_t error_capacity) {
    if (opus_pre_skip) *opus_pre_skip = 0;
    Output output = { .clip = callback, .context = context, .opus_pre_skip = opus_pre_skip };
    return decode_audio(data, count, output, error, error_capacity);
}
