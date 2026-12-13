package dev.rune;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;

/** Shared wire order with AndroidCommitContent. Report no text alongside keyboard image links. */
final class RuneContent {
    static final int LIMIT = 25 * 1024 * 1024;
    static final int MAX_URL = 16_384;
    private static final String[] MIME = {"image/png", "image/jpeg", "image/gif", "image/webp"};

    static String[] types() { return MIME.clone(); }

    static int index(String raw) {
        if (raw == null) return -1;
        int semi = raw.indexOf(';');
        String value = (semi < 0 ? raw : raw.substring(0, semi)).trim();
        for (int i = 0; i < value.length(); ++i) if (value.charAt(i) > 127) return -1;
        if (value.equalsIgnoreCase("image/jpg")) return 1;
        for (int i = 0; i < MIME.length; i++) if (MIME[i].equalsIgnoreCase(value)) return i;
        return -1;
    }

    static byte[] encodeLink(String link) {
        if (link == null || link.length() > MAX_URL) return new byte[0];
        byte[] bytes = link.getBytes(StandardCharsets.UTF_8);
        return bytes.length <= MAX_URL ? bytes : new byte[0];
    }

    static byte[] read(InputStream input, byte[] link, int limit) throws IOException {
        if (input == null || limit <= 0 || limit > LIMIT || link.length > MAX_URL) return null;
        byte[] chunk = new byte[16 * 1024];
        ByteArrayOutputStream output = new ByteArrayOutputStream();
        output.write(link);
        int seen = 0;
        for (;;) {
            int n = input.read(chunk, 0, Math.min(chunk.length, limit - seen + 1));
            if (n == -1) return seen > 0 ? output.toByteArray() : null;
            if (n <= 0 || n > limit - seen) return null;
            output.write(chunk, 0, n);
            seen += n;
        }
    }
}
