package dev.rune;

import android.content.Context;
import android.graphics.ImageFormat;
import android.media.AudioAttributes;
import android.media.AudioFocusRequest;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioTrack;
import android.media.Image;
import android.media.ImageReader;
import android.media.MediaCodec;
import android.media.MediaDataSource;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import android.media.PlaybackParams;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.os.SystemClock;
import java.io.File;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Android media backend shared by NativeActivity and embedded hosts. JNI
 * handles identify Swift registry entries, never Swift object addresses.
 * No worker, extractor, listener or queued frame retains a view or activity.
 */
final class RuneMediaPlayer {
    private static volatile Context application;
    private static final int READY = 1, ENDED = 2, SEEKING = 4, AUDIO = 8, ERROR = 16;
    private static final int EOS = MediaCodec.BUFFER_FLAG_END_OF_STREAM;

    private static native void nativeOnEvent(long handle);
    private static native long nativeStreamSize(long handle);
    private static native int nativeStreamRead(long handle, long position, byte[] bytes, int start, int size);
    private static native void nativeStreamClose(long handle);

    static void install(Context context) {
        application = context.getApplicationContext();
    }

    private static final class Stream extends MediaDataSource {
        private final long handle;
        private final AtomicBoolean closed = new AtomicBoolean();

        Stream(long id) throws IOException {
            if (id == 0) throw new IOException("Invalid media stream");
            handle = id;
        }

        @Override public long getSize() {
            return closed.get() ? -1 : nativeStreamSize(handle);
        }

        @Override public int readAt(long position, byte[] buffer, int offset, int size) throws IOException {
            if (closed.get() || position < 0 || offset < 0 || offset > buffer.length) return -1;
            int count = Math.min(size, Math.min(buffer.length - offset, 1 << 20));
            if (count <= 0) return 0;
            int read = nativeStreamRead(handle, position, buffer, offset, count);
            if (read < -1 || read > count) throw new IOException("Media stream read failed");
            return read;
        }

        @Override public void close() {
            if (closed.compareAndSet(false, true)) nativeStreamClose(handle);
        }
    }

    private static final class Source {
        final int kind;
        final String name;
        final Map<String, String> headers = new LinkedHashMap<>();
        final long stream;

        Source(int type, String path, String[] keys, String[] values, long id) {
            kind = type;
            name = path;
            stream = id;
            for (int i = 0; i < Math.min(keys.length, values.length); i++) {
                headers.put(keys[i], values[i]);
            }
        }

        ParcelFileDescriptor descriptor() throws IOException {
            if (kind == 2) return null;
            File file;
            if (kind == 0) {
                file = new File(name);
            } else if (kind == 1) {
                Uri uri = Uri.parse(name);
                String scheme = uri.getScheme();
                if ("http".equalsIgnoreCase(scheme) || "https".equalsIgnoreCase(scheme)) return null;
                if ("content".equalsIgnoreCase(scheme)) {
                    Context context = application;
                    if (context == null) throw new IOException("Android content resolver unavailable");
                    ParcelFileDescriptor fd = context.getContentResolver().openFileDescriptor(uri, "r");
                    if (fd == null) throw new IOException("ContentResolver returned no descriptor");
                    return fd;
                }
                if (!"file".equalsIgnoreCase(scheme)) throw new IOException("Unsupported media URI scheme");
                String host = uri.getHost();
                if (host != null && !host.isEmpty() && !"localhost".equalsIgnoreCase(host)) {
                    throw new IOException("Unsupported remote file host");
                }
                String path = uri.getPath();
                if (path == null) throw new IOException("File URI has no path");
                file = new File(path);
            } else {
                throw new IOException("Unknown media source");
            }
            if (!file.isFile()) throw new IOException("No such file " + file);
            return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY);
        }
    }

    private static void validateDimensions(int w, int h) throws IOException {
        if (w <= 0 || h <= 0 || w > 16384 || h > 16384 || (long) w * h > 33_554_432L) {
            throw new IOException("Invalid video frame dimensions " + w + "x" + h);
        }
    }

    private static int integer(MediaFormat format, String key, int fallback) {
        try {
            return format.containsKey(key) ? format.getInteger(key) : fallback;
        } catch (RuntimeException ignored) {
            return fallback;
        }
    }

    private static final class Tracks {
        int video = -1, audio = -1;
        MediaFormat videoFormat, audioFormat;
        long duration;
        int width, height, rotation;
        float fps;
        int standard = 1, range = 2, transfer = 3;

        Tracks(MediaExtractor extractor, boolean videoEnabled) throws IOException {
            for (int i = 0, count = extractor.getTrackCount(); i < count; i++) {
                MediaFormat format = extractor.getTrackFormat(i);
                String mime = format.getString(MediaFormat.KEY_MIME);
                if (mime == null) continue;
                try {
                    if (format.containsKey(MediaFormat.KEY_DURATION)) {
                        duration = Math.max(duration, format.getLong(MediaFormat.KEY_DURATION));
                    }
                } catch (RuntimeException ignored) {}
                if (videoEnabled && video < 0 && mime.startsWith("video/")) {
                    video = i;
                    videoFormat = format;
                    width = integer(format, MediaFormat.KEY_WIDTH, 0);
                    height = integer(format, MediaFormat.KEY_HEIGHT, 0);
                    validateDimensions(width, height);
                    rotation = integer(format, MediaFormat.KEY_ROTATION, 0);
                    // The Swift surface transform applies orientation exactly once.
                    format.setInteger(MediaFormat.KEY_ROTATION, 0);
                    try {
                        fps = format.getFloat(MediaFormat.KEY_FRAME_RATE);
                    } catch (RuntimeException ignored) {
                        fps = integer(format, MediaFormat.KEY_FRAME_RATE, 0);
                    }
                    updateColor(format);
                } else if (audio < 0 && mime.startsWith("audio/")) {
                    audio = i;
                    audioFormat = format;
                }
            }
            if (video < 0 && audio < 0) throw new IOException("No playable audio or video track found");
        }

        void updateColor(MediaFormat format) {
            standard = integer(format, MediaFormat.KEY_COLOR_STANDARD, standard);
            range = integer(format, MediaFormat.KEY_COLOR_RANGE, range);
            transfer = integer(format, MediaFormat.KEY_COLOR_TRANSFER, transfer);
        }

        long[] status(int flags, long position) {
            return new long[] { flags | READY | (audio >= 0 ? AUDIO : 0), duration, position,
                    width, height, rotation, Float.floatToRawIntBits(fps) & 0xffffffffL };
        }

        private static byte[] plane(Image.Plane plane) throws IOException {
            ByteBuffer bytes = plane.getBuffer();
            int size = bytes.remaining();
            if (size <= 0 || size > 67_108_864) throw new IOException("Invalid video plane size");
            byte[] result = new byte[size];
            bytes.get(result);
            return result;
        }

        Object[] packet(ImageReader reader, long pts) throws IOException, InterruptedException {
            // Surface output is asynchronous. A codec may signal EOS immediately
            // after releasing its only frame. Give that buffer time to arrive.
            Image available = reader.acquireLatestImage();
            for (int i = 0; available == null && i < 24; i++) {
                Thread.sleep(1);
                available = reader.acquireLatestImage();
            }
            if (available == null) return null;
            try (Image image = available) {
                int w = image.getWidth(), h = image.getHeight();
                validateDimensions(w, h);
                Image.Plane[] p = image.getPlanes();
                if (p.length < 3 || p[0].getPixelStride() != 1) {
                    throw new IOException("Invalid YUV_420_888 plane layout");
                }
                long[] meta = { w, h, rotation, pts, standard, range, transfer, p[0].getRowStride(),
                        p[1].getRowStride(), p[1].getPixelStride(), p[2].getRowStride(), p[2].getPixelStride() };
                return new Object[] { meta, plane(p[0]), plane(p[1]), plane(p[2]) };
            }
        }
    }

    private static void releaseCodec(MediaCodec codec) {
        if (codec == null) return;
        try { codec.stop(); } catch (RuntimeException ignored) {}
        try { codec.release(); } catch (RuntimeException ignored) {}
    }

    private static void releaseTrack(AudioTrack track) {
        if (track == null) return;
        try { track.pause(); } catch (RuntimeException ignored) {}
        try { track.flush(); } catch (RuntimeException ignored) {}
        try { track.release(); } catch (RuntimeException ignored) {}
    }

    private static void closeQuietly(AutoCloseable resource) {
        if (resource != null) try { resource.close(); } catch (Exception ignored) {}
    }

    /**
     * Register resources before any blocking operation. close() can interrupt
     * a stuck setDataSource and rejects later registrations by the worker.
     */
    private static final class Resources implements AutoCloseable {
        private boolean closed;
        private ParcelFileDescriptor fd;
        private Stream stream;
        private MediaExtractor extractor;
        private ImageReader reader;
        private MediaCodec video, audio;
        private AudioTrack track;

        MediaExtractor open(Source source) throws IOException {
            ParcelFileDescriptor file = source.descriptor();
            Stream data = source.kind == 2 ? new Stream(source.stream) : null;
            MediaExtractor result;
            synchronized (this) {
                if (closed) {
                    closeQuietly(file);
                    closeQuietly(data);
                    throw new IOException("Media player closed");
                }
                fd = file;
                stream = data;
                extractor = result = new MediaExtractor();
            }
            if (file != null) result.setDataSource(file.getFileDescriptor());
            else if (data != null) result.setDataSource(data);
            else result.setDataSource(source.name, source.headers);
            return result;
        }

        synchronized ImageReader reader(Tracks tracks, int capacity) throws IOException {
            if (closed) throw new IOException("Media player closed");
            return reader = ImageReader.newInstance(tracks.width, tracks.height,
                    ImageFormat.YUV_420_888, capacity);
        }

        MediaCodec decoder(MediaFormat format, ImageReader imageReader) throws IOException {
            String mime = format.getString(MediaFormat.KEY_MIME);
            if (mime == null) throw new IOException("Missing track MIME type");
            MediaCodec codec = MediaCodec.createDecoderByType(mime);
            synchronized (this) {
                if (closed) {
                    releaseCodec(codec);
                    throw new IOException("Media player closed");
                }
                if (imageReader != null) video = codec;
                else audio = codec;
            }
            codec.configure(format, imageReader != null ? imageReader.getSurface() : null, null, 0);
            codec.start();
            return codec;
        }

        AudioTrack output(MediaFormat format) throws IOException {
            AudioTrack previous;
            synchronized (this) {
                if (closed) throw new IOException("Media player closed");
                previous = track;
                track = null;
            }
            releaseTrack(previous);
            AudioTrack next = audioTrack(format);
            synchronized (this) {
                if (!closed) return track = next;
            }
            releaseTrack(next);
            throw new IOException("Media player closed");
        }

        @Override public void close() {
            synchronized (this) {
                if (closed) return;
                closed = true;
            }
            releaseCodec(video);
            releaseCodec(audio);
            releaseTrack(track);
            closeQuietly(reader);
            if (extractor != null) try { extractor.release(); } catch (RuntimeException ignored) {}
            closeQuietly(fd);
            closeQuietly(stream);
        }
    }

    static long[] probeMetadata(int kind, String path, String[] keys, String[] values,
                                long stream, boolean videoEnabled) throws IOException {
        try (Resources resources = new Resources()) {
            MediaExtractor extractor = resources.open(new Source(kind, path, keys, values, stream));
            return new Tracks(extractor, videoEnabled).status(0, 0);
        }
    }

    // If no input buffer is available, draining the output may release one.
    // In particular EOS has to be retried until it was actually queued.
    private static boolean feed(MediaCodec codec, MediaExtractor extractor, long wait) throws IOException {
        int index = codec.dequeueInputBuffer(wait);
        if (index < 0) return false;
        ByteBuffer data = codec.getInputBuffer(index);
        if (data == null) throw new IOException("Missing decoder input buffer");
        int size = extractor != null ? extractor.readSampleData(data, 0) : -1;
        if (size < 0) {
            codec.queueInputBuffer(index, 0, 0, 0, EOS);
            return true;
        }
        codec.queueInputBuffer(index, 0, size, Math.max(0, extractor.getSampleTime()), extractor.getSampleFlags());
        extractor.advance();
        return false;
    }

    static Object[] decodeStill(int kind, String path, String[] keys, String[] values,
                                long stream, long atUs) throws IOException, InterruptedException {
        try (Resources resources = new Resources()) {
            MediaExtractor extractor = resources.open(new Source(kind, path, keys, values, stream));
            Tracks tracks = new Tracks(extractor, true);
            if (tracks.video < 0) throw new IOException("No playable video track found");
            extractor.selectTrack(tracks.video);
            long target = Math.max(0, atUs);
            if (target > 0) extractor.seekTo(target, MediaExtractor.SEEK_TO_PREVIOUS_SYNC);
            ImageReader reader = resources.reader(tracks, 2);
            MediaCodec codec = resources.decoder(tracks.videoFormat, reader);
            MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
            boolean done = false;
            for (int i = 0; i < 600; i++) {
                if (!done) done = feed(codec, extractor, 5_000);
                int index = codec.dequeueOutputBuffer(info, 5_000);
                if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    tracks.updateColor(codec.getOutputFormat());
                } else if (index >= 0) {
                    long pts = Math.max(0, info.presentationTimeUs);
                    boolean eos = (info.flags & EOS) != 0;
                    boolean reached = pts >= target - 1_000 || eos;
                    codec.releaseOutputBuffer(index, reached);
                    if (reached) {
                        Object[] frame = tracks.packet(reader, pts);
                        if (frame != null) return frame;
                    }
                    if (eos) break;
                }
            }
            return null;
        }
    }

    private static AudioAttributes attributes() {
        return new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE).build();
    }

    private static AudioTrack audioTrack(MediaFormat format) {
        int rate = Math.max(4_000, Math.min(384_000, integer(format, MediaFormat.KEY_SAMPLE_RATE, 48_000)));
        int channels = Math.max(1, Math.min(8, integer(format, MediaFormat.KEY_CHANNEL_COUNT, 2)));
        int encoding = integer(format, MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT);
        if (encoding != AudioFormat.ENCODING_PCM_FLOAT && encoding != AudioFormat.ENCODING_PCM_8BIT) {
            encoding = AudioFormat.ENCODING_PCM_16BIT;
        }
        int mask;
        switch (channels) {
            case 1: mask = AudioFormat.CHANNEL_OUT_MONO; break;
            case 4: mask = AudioFormat.CHANNEL_OUT_QUAD; break;
            case 6: mask = AudioFormat.CHANNEL_OUT_5POINT1; break;
            case 8: mask = AudioFormat.CHANNEL_OUT_7POINT1_SURROUND; break;
            default: mask = AudioFormat.CHANNEL_OUT_STEREO;
        }
        int min = AudioTrack.getMinBufferSize(rate, mask, encoding);
        int capacity = min > 0 ? Math.max(min * 2, 4096) : 16384;
        AudioFormat output = new AudioFormat.Builder().setSampleRate(rate)
                .setEncoding(encoding).setChannelMask(mask).build();
        return new AudioTrack.Builder().setAudioAttributes(attributes()).setAudioFormat(output)
                .setBufferSizeInBytes(capacity).setTransferMode(AudioTrack.MODE_STREAM).build();
    }

    static RuneMediaPlayer open(int kind, String path, String[] keys, String[] values,
                                long stream, boolean video, boolean muted, float volume, long wake) {
        RuneMediaPlayer player = new RuneMediaPlayer(
                new Source(kind, path, keys, values, stream), video, muted, volume, wake);
        player.worker.start();
        return player;
    }

    private final Source source;
    private final boolean videoEnabled;
    private final long wakeHandle;
    private final Thread worker;
    private final Resources resources = new Resources();
    private volatile boolean closed;
    private boolean ended, seeking, muted;
    private float volume, targetRate, duck = 1;
    private boolean audioDirty = true, exactSeek;
    private long position, pendingSeek = -1;
    private Object[] latestFrame;
    private String error;
    private Tracks tracks;
    private AudioManager focusManager;
    private AudioFocusRequest focus;

    private RuneMediaPlayer(Source source, boolean video, boolean muted, float volume, long wake) {
        this.source = source;
        this.videoEnabled = video;
        this.muted = muted;
        this.volume = clampVolume(volume);
        this.wakeHandle = wake;
        worker = new Thread(this::runWorker, "rune-media-player");
        worker.setDaemon(true);
    }

    private static float clampVolume(float value) {
        return Float.isFinite(value) ? Math.min(1, Math.max(0, value)) : 0;
    }

    private static float rate(float value, float fallback) {
        return Float.isFinite(value) && value > 0 ? Math.min(64, Math.max(0.01f, value)) : fallback;
    }

    private void signal() {
        if (!closed && wakeHandle != 0) nativeOnEvent(wakeHandle);
    }

    synchronized long[] getStatusLongs() {
        int flags = (ended ? ENDED : 0) | (seeking ? SEEKING : 0) | (error != null ? ERROR : 0);
        return tracks != null ? tracks.status(flags, position) : new long[] { flags, 0, position, 0, 0, 0, 0 };
    }

    synchronized String getError() { return error; }

    synchronized Object[] takeFrame() {
        Object[] frame = latestFrame;
        latestFrame = null;
        return frame;
    }

    synchronized void seekTo(long target, boolean exact) {
        if (closed) return;
        position = pendingSeek = Math.max(0, target);
        exactSeek = exact;
        ended = false;
        seeking = true;
        latestFrame = null;
        notifyAll();
    }

    synchronized void setRate(float value) {
        if (closed) return;
        targetRate = rate(value, 0);
        if (targetRate > 0 && ended) seekTo(0, true);
        audioDirty = true;
        notifyAll();
    }

    synchronized void restart(float value) {
        if (closed) return;
        seekTo(0, true);
        setRate(rate(value, 1));
    }

    synchronized void setVolume(float value) {
        if (closed) return;
        volume = clampVolume(value);
        audioDirty = true;
        notifyAll();
    }

    synchronized void setMuted(boolean value) {
        if (closed) return;
        muted = value;
        audioDirty = true;
        notifyAll();
    }

    void pauseForBackground() { setRate(0); }

    void close() {
        synchronized (this) {
            if (closed) return;
            closed = true;
            latestFrame = null;
            targetRate = 0;
            notifyAll();
        }
        worker.interrupt();
        if (Thread.currentThread() != worker) {
            try { worker.join(1500); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        }
        abandonFocus();
        resources.close();
    }

    private void focusChanged(int change) {
        synchronized (this) {
            if (closed) return;
            switch (change) {
                case AudioManager.AUDIOFOCUS_LOSS:
                case AudioManager.AUDIOFOCUS_LOSS_TRANSIENT:
                    targetRate = 0;
                    break;
                case AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK:
                    duck = 0.2f;
                    break;
                case AudioManager.AUDIOFOCUS_GAIN:
                    duck = 1;
                    break;
                default:
                    return;
            }
            audioDirty = true;
            notifyAll();
        }
        signal();
    }

    private void requestFocus() {
        Context context = application;
        if (context == null) return;
        synchronized (this) {
            if (closed || focus != null || muted) return;
        }
        AudioManager manager = (AudioManager) context.getSystemService(Context.AUDIO_SERVICE);
        if (manager == null) return;
        AudioFocusRequest request = new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(attributes()).setOnAudioFocusChangeListener(this::focusChanged)
                .setWillPauseWhenDucked(false).build();
        try {
            if (manager.requestAudioFocus(request) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return;
            synchronized (this) {
                if (!closed && !muted && targetRate > 0) {
                    focusManager = manager;
                    focus = request;
                    return;
                }
            }
            manager.abandonAudioFocusRequest(request);
        } catch (RuntimeException ignored) {}
    }

    private void abandonFocus() {
        AudioManager manager;
        AudioFocusRequest request;
        synchronized (this) {
            manager = focusManager;
            request = focus;
            focusManager = null;
            focus = null;
            duck = 1;
        }
        if (request != null) {
            try { manager.abandonAudioFocusRequest(request); } catch (RuntimeException ignored) {}
        }
    }

    private void runWorker() {
        try {
            if (closed) return;
            MediaExtractor extractor = resources.open(source);
            Tracks selection = new Tracks(extractor, videoEnabled);
            if (videoEnabled && selection.video < 0) throw new IOException("No playable video track found");
            Playback playback = new Playback(selection, extractor);
            synchronized (this) {
                if (closed) return;
                tracks = selection;
            }
            signal();
            playback.run();
        } catch (Throwable failure) {
            synchronized (this) {
                if (closed) return;
                error = failure.getMessage();
                if (error == null || error.trim().isEmpty()) error = failure.getClass().getSimpleName();
                seeking = false;
            }
            signal();
        } finally {
            abandonFocus();
            resources.close();
        }
    }

    /** Only the decoder thread touches this state. Transport commands and
     * frame/status handoff synchronize on the outer object between samples. */
    private final class Playback {
        final MediaExtractor extractor;
        final Tracks selection;
        final MediaCodec.BufferInfo videoInfo = new MediaCodec.BufferInfo();
        final MediaCodec.BufferInfo audioInfo = new MediaCodec.BufferInfo();
        MediaCodec video, audio;
        ImageReader reader;
        AudioTrack output;
        boolean videoInputDone, audioInputDone, videoDone, audioDone;
        boolean playing, delivered, outputPlaying;
        float speed, appliedSpeed = 1;
        long anchorWall, anchorMedia, dropUntil = -1;

        Playback(Tracks selection, MediaExtractor extractor) throws IOException {
            this.selection = selection;
            this.extractor = extractor;
            if (selection.video >= 0) {
                extractor.selectTrack(selection.video);
                reader = resources.reader(selection, 3);
                video = resources.decoder(selection.videoFormat, reader);
            }
            if (selection.audio >= 0) {
                extractor.selectTrack(selection.audio);
                audio = resources.decoder(selection.audioFormat, null);
                output = resources.output(selection.audioFormat);
            }
            reset();
        }

        void reset() {
            videoDone = videoInputDone = delivered = video == null;
            audioDone = audioInputDone = audio == null;
        }

        void anchor(long us) {
            anchorWall = SystemClock.elapsedRealtime();
            anchorMedia = us;
        }

        void seek(long target, boolean exact) {
            if (outputPlaying) output.pause();
            outputPlaying = false;
            if (output != null) output.flush();
            extractor.seekTo(target, exact ? MediaExtractor.SEEK_TO_PREVIOUS_SYNC : MediaExtractor.SEEK_TO_CLOSEST_SYNC);
            if (video != null) {
                video.flush();
                closeQuietly(reader.acquireLatestImage());
            }
            if (audio != null) audio.flush();
            reset();
            dropUntil = exact ? target : -1;
            anchor(target);
            synchronized (RuneMediaPlayer.this) {
                if (pendingSeek >= 0 || closed) return;
                position = target;
                if (video == null) seeking = false;
            }
            signal();
        }

        void syncAudio(float gain, boolean silence) {
            if (output == null) return;
            output.setVolume(gain);
            if (playing) {
                if (silence) abandonFocus();
                else requestFocus();
                if (appliedSpeed != speed) {
                    try {
                        output.setPlaybackParams(new PlaybackParams().setSpeed(Math.max(0.25f, Math.min(4, speed))));
                        appliedSpeed = speed;
                    } catch (RuntimeException ignored) {}
                }
                if (!outputPlaying) output.play();
            } else {
                if (outputPlaying) output.pause();
                abandonFocus();
            }
            outputPlaying = playing;
        }

        void feedTracks() throws IOException {
            if (videoInputDone && audioInputDone) return;
            int sample = extractor.getSampleTrackIndex();
            if (sample < 0) {
                if (!videoInputDone) videoInputDone = feed(video, null, 2_000);
                if (!audioInputDone) audioInputDone = feed(audio, null, 2_000);
            } else if (sample == selection.video && !videoInputDone) {
                videoInputDone = feed(video, extractor, 2_000);
            } else if (sample == selection.audio && !audioInputDone) {
                audioInputDone = feed(audio, extractor, 2_000);
            } else {
                extractor.advance();
            }
        }

        void drainAudio() throws IOException {
            if (audioDone) return;
            int index = audio.dequeueOutputBuffer(audioInfo, 2_000);
            if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                output = resources.output(audio.getOutputFormat());
                outputPlaying = false;
                appliedSpeed = 1;
                synchronized (RuneMediaPlayer.this) { audioDirty = true; }
            } else if (index >= 0) {
                long pts = Math.max(0, audioInfo.presentationTimeUs);
                try {
                    if (playing && audioInfo.size > 0 && pts >= dropUntil - 1_000) {
                        ByteBuffer pcm = audio.getOutputBuffer(index);
                        if (pcm == null) throw new IOException("Missing PCM buffer");
                        pcm.position(audioInfo.offset);
                        pcm.limit(audioInfo.offset + audioInfo.size);
                        while (!closed && pcm.hasRemaining()) {
                            int count = output.write(pcm, pcm.remaining(), AudioTrack.WRITE_BLOCKING);
                            if (count < 0) throw new IOException("AudioTrack.write failed " + count);
                            if (count == 0) break;
                        }
                        if (video == null) synchronized (RuneMediaPlayer.this) {
                            if (pendingSeek < 0) position = pts;
                        }
                    }
                } finally {
                    audio.releaseOutputBuffer(index, false);
                }
                audioDone = (audioInfo.flags & EOS) != 0;
            }
        }

        boolean due(long pts, boolean eos) throws InterruptedException {
            if (!eos && pts < dropUntil - 1_000) return false;
            if (!playing || !delivered) return true;
            synchronized (RuneMediaPlayer.this) {
                while (!closed && pendingSeek < 0 && speed == targetRate && speed > 0) {
                    double elapsed = (SystemClock.elapsedRealtime() - anchorWall) * 1000.0 * speed;
                    double ahead = pts - anchorMedia - elapsed;
                    if (ahead <= 2_000) return eos || ahead >= -45_000;
                    long delay = Math.max(1, Math.min(100, (long) (ahead / speed / 1000)));
                    RuneMediaPlayer.this.wait(delay);
                }
                return !closed && pendingSeek < 0 && targetRate > 0;
            }
        }

        void drainVideo() throws IOException, InterruptedException {
            if (videoDone) return;
            int index = video.dequeueOutputBuffer(videoInfo, 4_000);
            if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                selection.updateColor(video.getOutputFormat());
            } else if (index >= 0) {
                long pts = Math.max(0, videoInfo.presentationTimeUs);
                videoDone = (videoInfo.flags & EOS) != 0;
                boolean render = due(pts, videoDone);
                video.releaseOutputBuffer(index, render);
                if (!render) return;
                Object[] packet = selection.packet(reader, pts);
                if (packet == null) return;
                synchronized (RuneMediaPlayer.this) {
                    if (closed || pendingSeek >= 0) return;
                    latestFrame = packet;
                    position = pts;
                    if (!delivered || seeking) {
                        delivered = true;
                        dropUntil = -1;
                        seeking = false;
                        anchor(pts);
                    }
                }
                signal();
            }
        }

        void run() throws IOException, InterruptedException {
            while (!closed) {
                long seek, current;
                float gain;
                boolean exact, dirty, silence;
                synchronized (RuneMediaPlayer.this) {
                    seek = pendingSeek;
                    pendingSeek = -1;
                    exact = exactSeek;
                    current = position;
                    silence = muted;
                    gain = silence ? 0 : volume * duck;
                    dirty = audioDirty || seek >= 0 || speed != targetRate;
                    audioDirty = false;
                    speed = targetRate;
                    playing = speed > 0 && !ended;
                }
                if (seek >= 0) seek(seek, exact);
                if (dirty) {
                    syncAudio(gain, silence);
                    anchor(current);
                }
                synchronized (RuneMediaPlayer.this) {
                    if (closed) return;
                    if (pendingSeek >= 0) continue;
                    if (!playing && (ended || (delivered && !seeking))) {
                        if (!audioDirty) RuneMediaPlayer.this.wait();
                        continue;
                    }
                }
                feedTracks();
                drainAudio();
                drainVideo();
                if (videoDone && audioDone) {
                    if (outputPlaying) output.pause();
                    outputPlaying = false;
                    abandonFocus();
                    synchronized (RuneMediaPlayer.this) {
                        if (pendingSeek >= 0 || closed) continue;
                        if (selection.duration > 0) position = selection.duration;
                        seeking = false;
                        ended = true;
                        targetRate = 0;
                    }
                    signal();
                }
            }
        }
    }
}
