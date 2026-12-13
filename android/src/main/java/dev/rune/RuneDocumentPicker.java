package dev.rune;

import android.app.Activity;
import android.content.ClipData;
import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import java.io.IOException;
import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** Storage Access Framework adapter shared by NativeActivity and embedded Views. */
final class RuneDocumentPicker {
    static final int REQUEST_CODE = 0x5258;
    interface Receiver { void deliver(JSONObject answer); }
    interface Launcher { void launch(long id, Intent intent); }

    private static volatile ContentResolver resolver;
    private final Receiver receiver;
    private Long pending;

    RuneDocumentPicker(Receiver receiver) { this.receiver = receiver; }

    // JNI worker opens must not capture an Activity, View or render thread.
    static boolean install(Object context) {
        if (!(context instanceof Context)) return false;
        Context app = ((Context) context).getApplicationContext();
        if (app == null) return false;
        resolver = app.getContentResolver();
        return resolver != null;
    }

    private static boolean valid(Uri uri) {
        return uri != null && ContentResolver.SCHEME_CONTENT.equals(uri.getScheme())
            && uri.getAuthority() != null && !uri.getAuthority().isEmpty();
    }

    static int openFd(byte[] document, boolean write) throws IOException {
        Uri uri = Uri.parse(new String(document, StandardCharsets.UTF_8));
        ContentResolver service = resolver;
        if (!valid(uri) || service == null) return -1;
        try (ParcelFileDescriptor fd = service.openFileDescriptor(uri, write ? "wt" : "r")) {
            return fd == null ? -1 : fd.detachFd();
        }
    }

    private String displayName(Uri uri) {
        ContentResolver service = resolver;
        if (service == null) return "";
        try (Cursor rows = service.query(uri, new String[] {OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (rows != null && rows.moveToFirst()) {
                int i = rows.getColumnIndex(OpenableColumns.DISPLAY_NAME);
                if (i >= 0 && !rows.isNull(i)) return rows.getString(i);
            }
        } catch (RuntimeException ignored) {
            // The grant can be read-only or write-only. Swift falls back to the URI leaf.
        }
        return "";
    }

    static Intent intent(JSONObject options) throws JSONException {
        boolean save = options.has("fileName");
        Intent intent = new Intent(save ? Intent.ACTION_CREATE_DOCUMENT : Intent.ACTION_OPEN_DOCUMENT);
        intent.addCategory(Intent.CATEGORY_OPENABLE);
        String type = options.optString("mimeType", "");
        intent.setType(type.isEmpty() ? (save ? "application/octet-stream" : "*/*") : type);
        if (save) {
            String name = options.getString("fileName");
            if (!name.isEmpty()) intent.putExtra(Intent.EXTRA_TITLE, name);
        } else {
            JSONArray extra = options.optJSONArray("extraMimeTypes");
            if (extra != null && extra.length() > 0) {
                String[] types = new String[extra.length()];
                for (int i = 0; i < types.length; ++i) types[i] = extra.getString(i);
                intent.putExtra(Intent.EXTRA_MIME_TYPES, types);
            }
            if (options.optBoolean("multiple", false)) intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
        }
        return intent;
    }

    void launch(long id, byte[] options, Launcher launcher) {
        pending = id;
        if (launcher == null) {
            fail(id, "no Android document picker launcher is registered on RuneView");
            return;
        }
        try {
            launcher.launch(id, intent(new JSONObject(new String(options, StandardCharsets.UTF_8))));
        } catch (RuntimeException | JSONException error) {
            fail(id, error.getMessage() == null ? error.getClass().getSimpleName() : error.getMessage());
        }
    }

    private void checkThread() {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            throw new IllegalStateException("Rune document results must be delivered on the UI thread");
        }
    }

    Long pendingRequest() { return pending; }
    void restoreRequest(Long id) { pending = id; }
    void clear() { pending = null; }

    boolean activityResult(int code, int result, Intent data) {
        if (code != REQUEST_CODE || pending == null) return false;
        activityResult(pending.longValue(), result, data);
        return true;
    }

    void activityResult(long id, int result, Intent data) {
        checkThread();
        if (pending == null || pending.longValue() != id) return;
        List<Uri> selected = new ArrayList<>();
        if (result == Activity.RESULT_OK && data != null) {
            ClipData clip = data.getClipData();
            if (clip != null && clip.getItemCount() > 0) {
                for (int i = 0; i < clip.getItemCount(); i++) {
                    ClipData.Item item = clip.getItemAt(i);
                    if (item != null && item.getUri() != null) selected.add(item.getUri());
                }
            } else if (data.getData() != null) {
                selected.add(data.getData());
            }
        }
        deliver(id, selected);
    }

    void cancel(long id) { deliver(id, Collections.emptyList()); }
    void fail(long id, String error) {
        answer(id, null, error == null ? "Android document pick failed" : error);
    }
    void deliver(long id, List<Uri> documents) { answer(id, documents, null); }

    private void answer(long id, List<Uri> documents, String error) {
        checkThread();
        if (pending == null || pending.longValue() != id) return;
        pending = null;
        try {
            // Long.toUnsignedString is unavailable before API 26.
            String key = id >= 0 ? Long.toString(id)
                : BigInteger.valueOf(id & Long.MAX_VALUE).setBit(63).toString();
            JSONObject answer = new JSONObject().put("id", key);
            if (error == null) {
                JSONArray items = new JSONArray();
                if (documents != null) {
                    for (Uri uri : documents) {
                        if (!valid(uri)) {
                            error = "Android document picker returned an invalid content URI";
                            break;
                        }
                        items.put(new JSONObject().put("uri", uri.toString()).put("name", displayName(uri)));
                    }
                }
                if (error == null) answer.put("documents", items);
            }
            if (error != null) answer.put("error", error);
            receiver.deliver(answer);
        } catch (JSONException impossible) {
            throw new AssertionError(impossible);
        }
    }
}
