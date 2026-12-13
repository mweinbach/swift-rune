package dev.rune;

import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ClipboardManager;
import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.PersistableBundle;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.UUID;

/** Process clipboard used from both activity and embedded view hosts. Install
 * on the UI thread. Reads and writes may run on an attached Swift worker. */
final class RuneClipboard {
    private static final String SENSITIVE = "android.content.extra.IS_SENSITIVE";
    private static final String SEQUENCE = "dev.rune.clip_seq";
    private static final int RICH_LIMIT = 4 * 1024 * 1024;
    private static final int IMAGE_LIMIT = 32 * 1024 * 1024;
    private static final long PIXEL_LIMIT = 64L * 1024 * 1024;
    private static final byte[] PNG = {(byte) 137, 80, 78, 71, 13, 10, 26, 10};

    private static Context application;
    private static ClipboardManager board;
    private static Handler ui;
    private static long revision = 1;
    private static long own;
    private static boolean cleared;

    private static native void changed(long revision);

    static synchronized boolean install(Object source) {
        if (board != null) return true;
        Context context = ((Context)source).getApplicationContext();
        if (context == null) return false;
        ClipboardManager candidate = (ClipboardManager)context.getSystemService(Context.CLIPBOARD_SERVICE);
        if (candidate == null) return false;
        ui = new Handler(Looper.getMainLooper());
        candidate.addPrimaryClipChangedListener(RuneClipboard::observe);
        application = context;
        board = candidate;
        return true;
    }

    static synchronized long revision() { return board == null ? -1 : revision; }

    private static long bump() {
        long next = revision == Long.MAX_VALUE ? 1 : revision + 1;
        revision = next;
        // Never enter the observer while a write is holding Swift's lock.
        ui.post(() -> changed(next));
        return next;
    }

    private static long sequence(ClipDescription description) {
        PersistableBundle extras = description == null ? null : description.getExtras();
        return extras == null ? 0 : extras.getLong(SEQUENCE, 0);
    }

    private static synchronized void observe() {
        if (board == null) return;
        ClipDescription description;
        try { description = board.getPrimaryClipDescription(); }
        catch (RuntimeException denied) { description = null; }
        if (own != 0 && sequence(description) == own) return;
        if (description == null && cleared) {
            cleared = false;
            return;
        }
        own = 0;
        cleared = false;
        bump();
    }

    private static long set(ClipData clip, boolean sensitive) {
        long token;
        do { token = UUID.randomUUID().getLeastSignificantBits(); } while (token == 0);
        PersistableBundle extras = new PersistableBundle();
        extras.putLong(SEQUENCE, token);
        if (sensitive) extras.putBoolean(SENSITIVE, true);
        clip.getDescription().setExtras(extras);
        long previous = own;
        own = token;
        cleared = false;
        try { board.setPrimaryClip(clip); }
        catch (RuntimeException denied) {
            own = previous;
            return -1;
        }
        return bump();
    }

    static synchronized long write(byte[] text, byte[] html, byte[] png, boolean secret) {
        if (board == null) return -1;
        try {
            if (!secret && png != null) {
                if (png.length > IMAGE_LIMIT || !isPng(png)) return -1;
                RuneClipboardProvider.Image next = RuneClipboardProvider.prepare(application, png);
                RuneClipboardProvider.Image old = RuneClipboardProvider.replace(next);
                long result = -1;
                try {
                    result = set(ClipData.newUri(application.getContentResolver(), "image", next.uri), false);
                    return result;
                } finally {
                    if (result < 0) {
                        RuneClipboardProvider.replace(old);
                        next.file.delete();
                    } else if (old != null) old.file.delete();
                }
            }
            if (text == null) return -1;
            String plain = new String(text, StandardCharsets.UTF_8);
            ClipData clip = !secret && html != null
                    ? ClipData.newHtmlText("html", plain, new String(html, StandardCharsets.UTF_8))
                    : ClipData.newPlainText(secret ? "secret" : "text", plain);
            long result = set(clip, secret);
            if (result >= 0) RuneClipboardProvider.clear(application);
            return result;
        } catch (IOException | RuntimeException denied) { return -1; }
    }

    static synchronized long clear(long expected) {
        if (board == null) return -1;
        try {
            // Check the OS mark as well as the local revision. A foreign
            // write may not have delivered its listener callback yet.
            if (expected >= 0 && (expected != revision || own == 0
                    || sequence(board.getPrimaryClipDescription()) != own)) return -1;
            if (Build.VERSION.SDK_INT >= 28) {
                if (board.hasPrimaryClip()) {
                    cleared = true;
                    board.clearPrimaryClip();
                    own = 0;
                    bump();
                }
            } else if (set(ClipData.newPlainText("", ""), false) < 0) {
                return -1;
            }
            RuneClipboardProvider.clear(application);
            return revision;
        } catch (RuntimeException denied) {
            cleared = false;
            return -1;
        }
    }

    /** One ClipboardManager snapshot. Mode 0 requests plain, 1 adds HTML,
     * 2 also imports a bitmap. Never read a third party's local file path. */
    static byte[][] read(int mode) {
        final ClipData clip;
        final Context context;
        try {
            synchronized (RuneClipboard.class) {
                if (board == null || !board.hasPrimaryClip()) return null;
                clip = board.getPrimaryClip();
                context = application;
            }
            if (clip == null || clip.getItemCount() == 0) return null;
            ClipData.Item item = clip.getItemAt(0);
            ClipDescription description = clip.getDescription();
            byte[] text = item.getText() == null ? null : item.getText().toString().getBytes(StandardCharsets.UTF_8);
            byte[] html = null, png = null;
            if (mode > 0 && item.getHtmlText() != null && item.getHtmlText().length() <= RICH_LIMIT) {
                html = item.getHtmlText().getBytes(StandardCharsets.UTF_8);
                if (html.length == 0 || html.length > RICH_LIMIT) html = null;
            }
            Uri uri = item.getUri();
            if (uri != null && "content".equals(uri.getScheme())) {
                String type;
                try { type = context.getContentResolver().getType(uri); }
                catch (RuntimeException denied) { type = null; }
                if (text == null && hasType(description, type, "text/")) {
                    text = readBounded(context, uri, RICH_LIMIT);
                }
                if (mode > 1 && hasType(description, type, "image/")) {
                    byte[] raw = readBounded(context, uri, IMAGE_LIMIT);
                    if (raw != null) png = isPng(raw) ? raw : decodePng(raw);
                }
            }
            if (text == null && html == null && png == null) return null;
            PersistableBundle details = description.getExtras();
            byte[] secret = details != null && details.getBoolean(SENSITIVE, false) ? new byte[]{1} : null;
            return new byte[][]{text, html, png, secret};
        } catch (RuntimeException denied) { return null; }
    }

    private static boolean hasType(ClipDescription desc, String resolved, String prefix) {
        if (resolved != null && resolved.regionMatches(true, 0, prefix, 0, prefix.length())) return true;
        for (int i = 0; i < desc.getMimeTypeCount(); ++i) {
            if (desc.getMimeType(i).regionMatches(true, 0, prefix, 0, prefix.length())) return true;
        }
        return false;
    }

    private static byte[] readBounded(Context context, Uri uri, int limit) {
        try (InputStream stream = context.getContentResolver().openInputStream(uri)) {
            if (stream == null) return null;
            ByteArrayOutputStream data = new ByteArrayOutputStream();
            byte[] temp = new byte[16384];
            for (;;) {
                int n = stream.read(temp, 0, Math.min(temp.length, limit + 1 - data.size()));
                if (n < 0) break;
                if (n == 0 || n > limit - data.size()) return null;
                data.write(temp, 0, n);
            }
            return data.toByteArray();
        } catch (IOException | RuntimeException denied) { return null; }
    }

    private static boolean isPng(byte[] bytes) {
        if (bytes.length < PNG.length) return false;
        for (int i = 0; i < PNG.length; ++i) if (bytes[i] != PNG[i]) return false;
        return true;
    }

    private static byte[] decodePng(byte[] source) {
        BitmapFactory.Options bounds = new BitmapFactory.Options();
        bounds.inJustDecodeBounds = true;
        BitmapFactory.decodeByteArray(source, 0, source.length, bounds);
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0
                || (long)bounds.outWidth * bounds.outHeight > PIXEL_LIMIT) return null;
        Bitmap image = BitmapFactory.decodeByteArray(source, 0, source.length);
        if (image == null) return null;
        try {
            ByteArrayOutputStream png = new ByteArrayOutputStream();
            if (!image.compress(Bitmap.CompressFormat.PNG, 100, png) || png.size() > IMAGE_LIMIT) return null;
            return png.toByteArray();
        } finally { image.recycle(); }
    }
}
