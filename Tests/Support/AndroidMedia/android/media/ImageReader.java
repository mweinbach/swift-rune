package android.media;

import android.view.Surface;

public final class ImageReader implements AutoCloseable {
    private final Surface surface = new Surface();
    public static ImageReader newInstance(int width, int height, int format, int max) { return new ImageReader(); }
    public Surface getSurface() { return surface; }
    public Image acquireLatestImage() {
        if (!surface.queued) return null;
        surface.queued = false;
        return new Image();
    }
    public void close() {}
}
