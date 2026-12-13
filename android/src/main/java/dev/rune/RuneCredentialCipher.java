package dev.rune;

import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Map;
import javax.crypto.Cipher;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** Shared by Android's Keystore-backed service and the JVM contract tests. */
final class RuneCredentialCipher {
    private static final int MAX_SECRET = 64 * 1024;
    private static final int IV_LEN = 12;
    private static final int TAG_LEN = 16;
    private static final int MIN_BLOB = 1 + IV_LEN + TAG_LEN;
    private static final int MAX_BLOB = MIN_BLOB + MAX_SECRET;

    interface Storage {
        SecretKey key(boolean create) throws GeneralSecurityException;
        String encode(byte[] bytes);
        byte[] decode(String encoded);
        Map<String, ?> snapshot();
        // A null value removes a key.
        boolean commit(Map<String, Object> changes);
    }

    private final Storage storage;
    RuneCredentialCipher(Storage storage) { this.storage = storage; }

    private static void wipe(byte[] bytes) {
        if (bytes != null) Arrays.fill(bytes, (byte)0);
    }

    private static boolean validEncoding(String text) {
        int n = text.length();
        if (n < 4 || n % 4 != 0 || n > ((MAX_BLOB + 2) / 3) * 4) return false;
        int end = n;
        if (text.charAt(end - 1) == '=') {
            end--;
            if (text.charAt(end - 1) == '=') end--;
        }
        for (int i = 0; i < end; i++) {
            char c = text.charAt(i);
            if (c != '+' && c != '/' && !(c >= '0' && c <= '9') &&
                !(c >= 'A' && c <= 'Z') && !(c >= 'a' && c <= 'z')) return false;
        }
        return true;
    }

    private String encrypt(byte[] secret, byte[] aad) throws GeneralSecurityException {
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, storage.key(true));
        byte[] iv = cipher.getIV();
        byte[] encrypted = null;
        byte[] blob = null;
        try {
            if (iv == null || iv.length != IV_LEN) throw new GeneralSecurityException("unexpected IV");
            cipher.updateAAD(aad);
            encrypted = cipher.doFinal(secret);
            if (encrypted.length != secret.length + TAG_LEN) throw new GeneralSecurityException("unexpected tag");
            blob = new byte[1 + IV_LEN + encrypted.length];
            blob[0] = 1;
            System.arraycopy(iv, 0, blob, 1, IV_LEN);
            System.arraycopy(encrypted, 0, blob, IV_LEN + 1, encrypted.length);
            return storage.encode(blob);
        } finally { wipe(iv); wipe(encrypted); wipe(blob); }
    }

    private byte[] decrypt(Object value, byte[] aad) throws GeneralSecurityException {
        if (!(value instanceof String) || !validEncoding((String)value))
            throw new GeneralSecurityException("invalid stored credential");
        byte[] blob = storage.decode((String)value);
        try {
            if (blob.length < MIN_BLOB || blob.length > MAX_BLOB || blob[0] != 1)
                throw new GeneralSecurityException("invalid stored credential");
            SecretKey key = storage.key(false);
            if (key == null) throw new GeneralSecurityException("missing Keystore key");
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(128, blob, 1, IV_LEN));
            cipher.updateAAD(aad);
            return cipher.doFinal(blob, 1 + IV_LEN, blob.length - 1 - IV_LEN);
        } finally { wipe(blob); }
    }

    // SharedPreferences updates process memory before commit() reports a
    // disk failure. Restore the prior values under the same lock on failure.
    private void apply(Map<String, ?> snapshot, Map<String, Object> changes) throws GeneralSecurityException {
        Map<String, Object> restore = new HashMap<>();
        for (String key : changes.keySet()) restore.put(key, snapshot.get(key));
        boolean saved = false;
        try {
            saved = storage.commit(changes);
            if (!saved) throw new GeneralSecurityException("preference commit failed");
        } finally {
            if (!saved) storage.commit(restore);
        }
    }

    // Numeric operations are mirrored in RuneAndroidSemantics.h.
    synchronized Object[] perform(int op, String key, String replacePrefix, byte[] aad, byte[] secret)
            throws GeneralSecurityException {
        if (key == null || key.isEmpty() || secret.length > MAX_SECRET)
            return new Object[] {"invalid:credential dimensions", null};
        Map<String, ?> snapshot = storage.snapshot();
        Map<String, Object> changes = new HashMap<>();
        switch (op) {
            case 0: // read, never create a key in response to an unreadable credential
                if (!snapshot.containsKey(key)) return new Object[] {"missing", null};
                return new Object[] {"ok", decrypt(snapshot.get(key), aad)};
            case 1: // atomic service replacement or exact-account write
                String encrypted = encrypt(secret, aad);
                if (replacePrefix != null && !replacePrefix.isEmpty()) {
                    for (String old : snapshot.keySet())
                        if (old.startsWith(replacePrefix)) changes.put(old, null);
                }
                changes.put(key, encrypted);
                apply(snapshot, changes);
                return new Object[] {"ok", null};
            case 2:
            case 3:
                for (String old : snapshot.keySet())
                    if (op == 2 ? old.equals(key) : old.startsWith(key)) changes.put(old, null);
                if (changes.isEmpty()) return new Object[] {"ok:0", null};
                apply(snapshot, changes);
                return new Object[] {"ok:1", null};
            case 4:
                ByteArrayOutputStream keys = new ByteArrayOutputStream();
                for (String old : snapshot.keySet()) {
                    if (!old.startsWith(key)) continue;
                    // The Swift decoder rejects malformed keys and duplicate
                    // separators. Newlines cannot introduce a synthetic key.
                    if (old.indexOf('\n') >= 0) throw new GeneralSecurityException("invalid credential key");
                    byte[] bytes = old.getBytes(StandardCharsets.UTF_8);
                    keys.write(bytes, 0, bytes.length);
                    keys.write('\n');
                }
                return new Object[] {"ok", keys.toByteArray()};
            default: return new Object[] {"invalid:unknown operation", null};
        }
    }
}
