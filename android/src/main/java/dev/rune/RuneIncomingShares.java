package dev.rune;

import android.content.ClipData;
import android.content.ContentResolver;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.provider.OpenableColumns;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.List;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** Convert Android Sharesheet intents without opening any attachments. The
 * provider's content URI remains the authority for all subsequent reads. */
final class RuneIncomingShares {
    private static final int MAX_TEXT = 4 * 1024 * 1024;
    private static final int MAX_FILES = 256;
    private static final int MAX_URI = 32_768;
    private RuneIncomingShares() {}

    private static String bounded(CharSequence source, int limit) {
        if (source == null || source.length() == 0 || source.length() > limit) return null;
        String text = source.toString();
        if (text.indexOf(0) >= 0 || !StandardCharsets.UTF_8.newEncoder().canEncode(text) ||
            text.getBytes(StandardCharsets.UTF_8).length > limit) return null;
        return text;
    }

    private static String text(Intent intent, String key, int limit) {
        try { return bounded(intent.getCharSequenceExtra(key), limit); }
        catch (RuntimeException malformed) { return null; }
    }

    private static String sharedText(Intent intent, boolean multiple) {
        String single = text(intent, Intent.EXTRA_TEXT, MAX_TEXT);
        if (!multiple || single != null) return single;
        try {
            List<CharSequence> texts = intent.getCharSequenceArrayListExtra(Intent.EXTRA_TEXT);
            if (texts == null) return null;
            StringBuilder joined = new StringBuilder();
            for (CharSequence part : texts) {
                if (part == null || part.length() == 0) continue;
                if (joined.length() != 0) joined.append('\n');
                if (part.length() > MAX_TEXT - joined.length()) return null;
                joined.append(part);
            }
            return bounded(joined, MAX_TEXT);
        } catch (RuntimeException malformed) { return null; }
    }

    private static void add(LinkedHashMap<String, Uri> values, Uri uri) {
        if (values.size() >= MAX_FILES || uri == null || !"content".equalsIgnoreCase(uri.getScheme())) return;
        String key = bounded(uri.toString(), MAX_URI);
        if (key == null || !key.regionMatches(true, 0, "content://", 0, 10) ||
            key.length() <= 10 || key.charAt(10) == '/') return;
        values.put(key, uri);
    }

    @SuppressWarnings("deprecation")
    private static LinkedHashMap<String, Uri> streams(Intent intent, boolean multiple) {
        LinkedHashMap<String, Uri> values = new LinkedHashMap<>();
        if (multiple) {
            try {
                List<Uri> items = Build.VERSION.SDK_INT >= 33
                    ? intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri.class)
                    : intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
                if (items != null) for (Uri uri : items) {
                    add(values, uri);
                    if (values.size() == MAX_FILES) break;
                }
            } catch (RuntimeException malformed) {}
        }
        if (values.isEmpty()) {
            try {
                Uri single = Build.VERSION.SDK_INT >= 33
                    ? intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri.class)
                    : intent.getParcelableExtra(Intent.EXTRA_STREAM);
                add(values, single);
            } catch (RuntimeException malformed) {}
        }
        try {
            ClipData clip = intent.getClipData();
            if (clip != null) {
                for (int i = 0; values.size() < MAX_FILES && i < clip.getItemCount(); i++)
                    add(values, clip.getItemAt(i).getUri());
            }
        } catch (RuntimeException malformed) {}
        return values;
    }

    private static JSONObject metadata(ContentResolver resolver, Uri uri) throws JSONException {
        JSONObject file = new JSONObject().put("uri", uri.toString()).put("name", "");
        try { file.put("mime", bounded(resolver.getType(uri), 256)); }
        catch (RuntimeException ignored) {}
        try (Cursor cursor = resolver.query(uri, new String[] { OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE },
                                            null, null, null)) {
            if (cursor != null && cursor.moveToFirst()) {
                int name = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME);
                int size = cursor.getColumnIndex(OpenableColumns.SIZE);
                if (name >= 0 && !cursor.isNull(name)) {
                    String value = bounded(cursor.getString(name), MAX_URI);
                    if (value != null) file.put("name", value);
                }
                if (size >= 0 && !cursor.isNull(size)) {
                    long value = cursor.getLong(size);
                    if (value >= 0) file.put("size", value);
                }
            }
        } catch (RuntimeException denied) {}
        return file;
    }

    static boolean deliver(RuneHostBridge host, Intent intent, boolean created, boolean recreated) {
        if (host == null || intent == null || (created && recreated) ||
            (intent.getFlags() & Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return false;
        String action = intent.getAction();
        boolean multiple = Intent.ACTION_SEND_MULTIPLE.equals(action);
        if (!multiple && !Intent.ACTION_SEND.equals(action)) return false;
        try {
            String text = sharedText(intent, multiple);
            String subject = text(intent, Intent.EXTRA_SUBJECT, 4096);
            String html = text(intent, Intent.EXTRA_HTML_TEXT, MAX_TEXT);
            JSONArray files = new JSONArray();
            ContentResolver resolver = host.hostView().getContext().getContentResolver();
            for (Uri uri : streams(intent, multiple).values()) files.put(metadata(resolver, uri));
            if (text == null && subject == null && html == null && files.length() == 0) return false;
            JSONObject packet = new JSONObject().put("created", created).put("recreated", recreated)
                .put("action", action).put("flags", intent.getFlags()).put("text", text)
                .put("subject", subject).put("html", html).put("mime", bounded(intent.getType(), 256))
                .put("files", files);
            return host.runeAction("incomingShare", -1, packet);
        } catch (JSONException | RuntimeException ignored) { return false; }
    }
}
