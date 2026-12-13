package android.media;

import android.view.Surface;
import java.nio.ByteBuffer;

public final class MediaCodec {
    private Surface surface;
    private boolean pending, retry;
    private long time;
    private int flags;

    public static class BufferInfo {
        public int flags, offset, size;
        public long presentationTimeUs;
    }
    public static MediaCodec createDecoderByType(String mime) { return new MediaCodec(); }
    public void configure(MediaFormat input, Surface target, MediaCrypto crypto, int flags) {
        surface = target;
    }
    public void start() {}
    public void stop() {}
    public void flush() { pending = false; }
    public void release() {}
    public int dequeueInputBuffer(long us) {
        if (retry) { retry = false; return -1; }
        return 0;
    }
    public ByteBuffer getInputBuffer(int i) { return ByteBuffer.allocate(4); }
    public void queueInputBuffer(int i, int offset, int n, long pts, int flags) {
        assert !pending;
        pending = true;
        retry = true;
        time = pts;
        this.flags = flags;
    }
    public int dequeueOutputBuffer(BufferInfo info, long wait) {
        if (!pending) return -1;
        pending = false;
        info.presentationTimeUs = time;
        info.size = flags == 0 ? 1 : 0;
        info.flags = flags;
        return 0;
    }
    public void releaseOutputBuffer(int i, boolean show) { surface.queued = show && flags == 0; }
}
