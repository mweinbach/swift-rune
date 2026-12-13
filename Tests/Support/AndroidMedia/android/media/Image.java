package android.media;

import java.nio.ByteBuffer;

public final class Image implements AutoCloseable {
    public static int testStride = 5;
    public static final class Plane {
        private final int step;
        Plane(int step) { this.step = step; }
        public int getRowStride() { return testStride; }
        public int getPixelStride() { return step; }
        public ByteBuffer getBuffer() { return ByteBuffer.wrap(new byte[] {1,2,3,4,0,5,6,7,8}); }
    }
    public Plane[] getPlanes() { return new Plane[]{ new Plane(1), new Plane(2), new Plane(2) }; }
    public int getWidth() { return 4; }
    public int getHeight() { return 2; }
    public void close() {}
}
