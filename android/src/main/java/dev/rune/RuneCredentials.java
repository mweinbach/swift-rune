package dev.rune;

import android.content.Context;
import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyPermanentlyInvalidatedException;
import android.security.keystore.KeyProperties;
import android.security.keystore.UserNotAuthenticatedException;
import android.util.Base64;
import java.io.IOException;
import java.security.GeneralSecurityException;
import java.security.Key;
import java.security.KeyStore;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;

/** Android credentials use the same key alias, preference keys, AAD and
 * versioned AES-256-GCM blob format as the native Rune runtime. */
final class RuneCredentials implements RuneCredentialCipher.Storage {
    private static final String KEYSTORE = "AndroidKeyStore";
    private static final String ALIAS = "dev.rune.credentials.aes256gcm.v1";
    private static volatile RuneCredentialCipher store;
    private final SharedPreferences prefs;

    private RuneCredentials(Context context) {
        prefs = context.getSharedPreferences("dev.rune.credentials.v1", Context.MODE_PRIVATE);
    }

    static synchronized boolean install(Object host) {
        if (store != null) return true;
        if (!(host instanceof Context) || android.os.Build.VERSION.SDK_INT < 23) return false;
        Context app = ((Context)host).getApplicationContext();
        if (app == null) return false;
        store = new RuneCredentialCipher(new RuneCredentials(app));
        return true;
    }

    static Object[] perform(int op, String key, String prefix, byte[] aad, byte[] secret) {
        try {
            RuneCredentialCipher active = store;
            if (active == null) return new Object[] {"unsupported", null};
            return active.perform(op, key, prefix, aad, secret);
        } catch (UserNotAuthenticatedException denied) {
            return new Object[] {"denied:authentication required", null};
        } catch (KeyPermanentlyInvalidatedException invalidated) {
            return new Object[] {"failed:Android Keystore key permanently invalidated", null};
        } catch (GeneralSecurityException | RuntimeException error) {
            // A provider can put sensitive data into its exception message.
            return new Object[] {"failed:Android credential store (" + error.getClass().getSimpleName() + ")", null};
        } finally { if (secret != null) Arrays.fill(secret, (byte)0); }
    }

    @Override public SecretKey key(boolean create) throws GeneralSecurityException {
        KeyStore keys = KeyStore.getInstance(KEYSTORE);
        try { keys.load(null); } catch (IOException e) { throw new GeneralSecurityException(e); }
        if (keys.containsAlias(ALIAS)) {
            Key key = keys.getKey(ALIAS, null);
            if (key instanceof SecretKey) return (SecretKey)key;
            throw new GeneralSecurityException("invalid Android Keystore alias");
        }
        if (!create) return null;
        KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE);
        generator.init(new KeyGenParameterSpec.Builder(ALIAS,
                KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
            .setKeySize(256).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true).build());
        return generator.generateKey();
    }

    @Override public String encode(byte[] bytes) { return Base64.encodeToString(bytes, Base64.NO_WRAP); }
    @Override public byte[] decode(String text) { return Base64.decode(text, Base64.NO_WRAP); }
    @Override public Map<String, ?> snapshot() { return prefs.getAll(); }

    @SuppressWarnings("unchecked")
    @Override public boolean commit(Map<String, Object> changes) {
        SharedPreferences.Editor editor = prefs.edit();
        for (Map.Entry<String, Object> e : changes.entrySet()) {
            String key = e.getKey();
            Object value = e.getValue();
            if (value == null) editor.remove(key);
            else if (value instanceof String) editor.putString(key, (String)value);
            else if (value instanceof Boolean) editor.putBoolean(key, (Boolean)value);
            else if (value instanceof Integer) editor.putInt(key, (Integer)value);
            else if (value instanceof Long) editor.putLong(key, (Long)value);
            else if (value instanceof Float) editor.putFloat(key, (Float)value);
            else if (value instanceof Set) editor.putStringSet(key, new HashSet<>((Set<String>)value));
            else throw new IllegalArgumentException("unsupported stored type");
        }
        return editor.commit();
    }
}
