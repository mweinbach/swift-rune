package android.media;

import java.io.IOException;
import java.nio.ByteBuffer;

public final class MediaExtractor {
    private int sample;
    public void setDataSource(MediaDataSource source) throws IOException {
        if (source.getSize() != 5) throw new IOException("Média 🌍");
        byte[] bytes = new byte[16];
        assert source.readAt(1, bytes, 4, 6) == 4;
        assert bytes[3] == 0 && bytes[4] == 4 && bytes[7] == 1 && bytes[8] == 0;
        assert source.readAt(5, bytes, 1, 2) == -1;
        assert source.readAt(0, bytes, 0, 0) == 0;
    }
    public void setDataSource(String name, java.util.Map<String, String> headers) {
        assert "https://example.invalid/🌍".equals(name);
        assert "clé\0🦊".equals(headers.get("X-Rune"));
    }
    public int getTrackCount() { return 1; }
    public MediaFormat getTrackFormat(int index) { return new MediaFormat(); }
    public void selectTrack(int index) { assert index == 0; }
    public int getSampleTrackIndex() { return sample < 2 ? 0 : -1; }
    public long getSampleTime() { return sample * 100_000L; }
    public int getSampleFlags() { return 0; }
    public void seekTo(long us, int mode) { sample = 0; }
    public int readSampleData(ByteBuffer bytes, int index) { return sample < 2 ? 1 : -1; }
    public boolean advance() { return ++sample < 2; }
    public void release() {}
}
