package dev.rune;

import android.content.ClipDescription;
import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.content.pm.ProviderInfo;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;

import java.io.File;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.IOException;
import java.util.UUID;

/**
 * Read-only access to the single PNG currently offered by this application.
 * Declare this provider unexported with grantUriPermissions and authority
 * ${applicationId}.rune.clipboard to opt into image copy. ClipboardManager
 * grants a pasting app temporary access to the random, per-write URI.
 */
public final class RuneClipboardProvider extends ContentProvider {
    private static final String MIME = "image/png";
    private static final String DIRECTORY = "rune-clipboard";
    private static final String[] COLUMNS = { OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE };
    private static Image image;

    static final class Image {
        final Uri uri;
        final File file;
        final int bytes;
        Image(Uri uri, File file, int bytes) { this.uri = uri; this.file = file; this.bytes = bytes; }
    }

    @SuppressWarnings("deprecation")
    static Image prepare(Context context, byte[] png) throws IOException {
        String authority = context.getPackageName() + ".rune.clipboard";
        ProviderInfo info = context.getPackageManager().resolveContentProvider(authority, 0);
        if (info == null || !context.getPackageName().equals(info.packageName)
                || info.exported || !info.grantUriPermissions || !info.enabled) {
            throw new IOException("Missing or unsafe Rune clipboard provider declaration");
        }
        File dir = new File(context.getCacheDir(), DIRECTORY);
        if (!dir.isDirectory() && !dir.mkdirs()) throw new IOException("Cannot create clipboard cache");
        String name = UUID.randomUUID().toString() + ".png";
        File target = new File(dir, name);
        try (FileOutputStream stream = new FileOutputStream(target)) {
            stream.write(png);
        } catch (IOException failed) {
            target.delete();
            throw failed;
        }
        Uri uri = new Uri.Builder().scheme("content").authority(authority)
                .appendPath("image").appendPath(name).build();
        return new Image(uri, target, png.length);
    }

    static synchronized Image replace(Image next) {
        Image old = image;
        image = next;
        return old;
    }

    static synchronized void clear(Context context) {
        image = null;
        // Also drop inaccessible images left by a previous application process.
        File[] files = new File(context.getCacheDir(), DIRECTORY).listFiles();
        if (files != null) for (File file : files) {
            if (file.getName().endsWith(".png")) file.delete();
        }
    }

    private static synchronized Image current(Uri uri) {
        return image != null && image.uri.equals(uri) ? image : null;
    }

    @Override public boolean onCreate() { return true; }
    @Override public String getType(Uri uri) { return current(uri) != null ? MIME : null; }
    @Override public String[] getStreamTypes(Uri uri, String filter) {
        return current(uri) != null && ClipDescription.compareMimeTypes(MIME, filter) ? new String[]{MIME} : null;
    }

    @Override public Cursor query(Uri uri, String[] projection, String selection, String[] args, String sort) {
        Image item = current(uri);
        if (item == null) return null;
        String[] keys = projection == null || projection.length == 0 ? COLUMNS : projection;
        MatrixCursor cursor = new MatrixCursor(keys, 1);
        Object[] row = new Object[keys.length];
        for (int i = 0; i < keys.length; ++i) {
            if (OpenableColumns.DISPLAY_NAME.equals(keys[i])) row[i] = "clipboard.png";
            if (OpenableColumns.SIZE.equals(keys[i])) row[i] = (long) item.bytes;
        }
        cursor.addRow(row);
        return cursor;
    }

    @Override public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        if (!"r".equals(mode)) throw new SecurityException("Read-only clipboard image");
        Image item = current(uri);
        if (item == null) throw new FileNotFoundException("Expired clipboard image");
        return ParcelFileDescriptor.open(item.file, ParcelFileDescriptor.MODE_READ_ONLY);
    }

    @Override public Uri insert(Uri uri, ContentValues values) { throw new UnsupportedOperationException(); }
    @Override public int update(Uri uri, ContentValues values, String where, String[] args) {
        throw new UnsupportedOperationException();
    }
    @Override public int delete(Uri uri, String where, String[] args) { throw new UnsupportedOperationException(); }
}
