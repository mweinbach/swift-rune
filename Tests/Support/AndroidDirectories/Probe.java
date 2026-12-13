import java.io.File;
import java.nio.charset.StandardCharsets;
import java.util.Objects;

public final class Probe {
    private static native byte[][] capture(Object context);
    static class CacheOnly {
        public File getCacheDir() { return new File("/tmp/缓存"); }
    }
    static class Host extends CacheOnly {
        public File getFilesDir() { return new File("/tmp/📁 files"); }
    }

    private static String decode(byte[] value) {
        return value == null ? null : new String(value, StandardCharsets.UTF_8);
    }

    private static void check(Object context, String files, String cache) {
        byte[][] result = capture(context);
        assert Objects.equals(decode(result[0]), files);
        assert Objects.equals(decode(result[1]), cache);
    }

    public static void main(String[] args) {
        System.load(args[0]);
        check(null, null, null);
        check(new Object(), null, null);
        check(new CacheOnly(), null, "/tmp/缓存");
        check(new Host() {
            public File getFilesDir() { throw new SecurityException(); }
        }, null, "/tmp/缓存");
        check(new Host() {
            public File getCacheDir() { return null; }
        }, "/tmp/📁 files", null);
        check(new Host() {
            public File getFilesDir() { return new File("/") {
                public String getAbsolutePath() { return "/data/\0truncated"; }
            }; }
            public File getCacheDir() { return new File("/") {
                public String getAbsolutePath() { return "relative"; }
            }; }
        }, null, null);
        Host host = new Host();
        for (int i = 0; i < 1024; ++i) check(host, "/tmp/📁 files", "/tmp/缓存");
        System.out.println("Android directory capture passed");
    }
}
