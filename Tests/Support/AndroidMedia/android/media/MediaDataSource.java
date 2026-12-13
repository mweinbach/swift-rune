package android.media;

import java.io.Closeable;
import java.io.IOException;

public abstract class MediaDataSource implements Closeable {
    public abstract long getSize() throws IOException;
    public abstract int readAt(long offset, byte[] bytes, int start, int count) throws IOException;
}
