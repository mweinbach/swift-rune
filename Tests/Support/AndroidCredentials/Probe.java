package dev.rune;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collections;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.atomic.AtomicInteger;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;

// Uses the actual credential format, AAD and transactional code with disposable
// in-memory storage and a fresh JCE key. Never consults a user's keychain.
public final class Probe implements RuneCredentialCipher.Storage {
    private final Map<String, Object> data = new HashMap<>();
    private final RuneCredentialCipher store = new RuneCredentialCipher(this);
    private SecretKey current;
    private boolean failNext;
    private static final String PREFIX = "v1:ZGVtbw:";
    private static final String A = PREFIX + "YQ";
    private static final String B = PREFIX + "Yg";
    private static final byte[] AA = "rune:credentials:android:aad:v1\0\0\0\0\4demo\0\0\0\1a".getBytes(StandardCharsets.UTF_8);
    private static final byte[] AB = "rune:credentials:android:aad:v1\0\0\0\0\4demo\0\0\0\1b".getBytes(StandardCharsets.UTF_8);
    private static final byte[] EMPTY = new byte[0];
    private static final byte[] SECRET = { 0, (byte)255, 65, 127, (byte)128, 1, 0 };

    @Override public SecretKey key(boolean create) throws GeneralSecurityException {
        if (current == null && create) {
            KeyGenerator generator = KeyGenerator.getInstance("AES");
            generator.init(256);
            current = generator.generateKey();
        }
        return current;
    }

    @Override public String encode(byte[] bytes) { return Base64.getEncoder().encodeToString(bytes); }
    @Override public byte[] decode(String encoded) { return Base64.getDecoder().decode(encoded); }
    @Override public Map<String, ?> snapshot() { return Collections.unmodifiableMap(new HashMap<>(data)); }
    @Override public boolean commit(Map<String, Object> changes) {
        for (Map.Entry<String, Object> item : changes.entrySet()) {
            if (item.getValue() != null) data.put(item.getKey(), item.getValue());
            else data.remove(item.getKey());
        }
        if (!failNext) return true;
        failNext = false;
        return false;
    }

    private static void check(boolean ok) {
        if (!ok) throw new AssertionError("unexpected credential result");
    }

    private Object[] run(int op, String key, String prefix, byte[] aad, byte[] value) throws Exception {
        return store.perform(op, key, prefix, aad, value);
    }

    private byte[] read(String key, byte[] aad) throws Exception {
        Object[] reply = run(0, key, null, aad, EMPTY);
        check(reply[0].equals("ok"));
        return (byte[])reply[1];
    }

    private void malformed(Object raw) throws Exception {
        Object saved = data.put(A, raw);
        try {
            read(A, AA);
            throw new AssertionError("bad ciphertext accepted");
        } catch (GeneralSecurityException | IllegalArgumentException expected) {
            // Authentication failure and invalid framing have the same public outcome.
        } finally { data.put(A, saved); }
    }

    private void test() throws Exception {
        check(run(0, A, null, AA, EMPTY)[0].equals("missing") && current == null);
        check(run(1, A, null, AA, SECRET)[0].equals("ok"));
        String first = (String)data.get(A);
        check(Arrays.equals(SECRET, read(A, AA)));
        check(decode(first).length == SECRET.length + 29 && decode(first)[0] == 1);
        check(run(1, A, null, AA, SECRET)[0].equals("ok") && !first.equals(data.get(A)));
        run(1, B, null, AB, EMPTY);
        check(read(B, AB).length == 0);
        malformed(data.get(B)); // different account and AAD
        for (Object raw : new Object[] { 1, true, "", "AB C", "A===", "xxxx", "xx=x", encode(new byte[65536 + 30]) })
            malformed(raw);
        byte[] bytes = decode(first);
        for (int i = 0; i < bytes.length; i++) {
            bytes[i] ^= 1;
            malformed(encode(bytes));
            bytes[i] ^= 1;
        }
        SecretKey saved = current;
        current = null;
        malformed(data.get(A));
        check(current == null);
        current = saved;
        byte[] limit = new byte[65536];
        check(run(1, B, null, AB, limit)[0].equals("ok") && read(B, AB).length == limit.length);
        check(run(1, A, null, AA, new byte[65537])[0].toString().startsWith("invalid:"));
        for (int op : new int[] { 1, 2, 3 }) {
            Map<String, ?> before = snapshot();
            failNext = true;
            try {
                run(op, op == 3 ? PREFIX : A, PREFIX, AA, SECRET);
                throw new AssertionError("failed commit reported success");
            } catch (GeneralSecurityException expected) { check(before.equals(snapshot())); }
        }
        check(run(1, A, PREFIX, AA, SECRET)[0].equals("ok") && data.size() == 1);
        check(new String((byte[])run(4, PREFIX, null, EMPTY, EMPTY)[1], StandardCharsets.UTF_8).equals(A + "\n"));
        AtomicInteger deleted = new AtomicInteger();
        AtomicInteger failed = new AtomicInteger();
        Thread[] threads = new Thread[24];
        for (int i = 0; i < threads.length; i++) {
            threads[i] = new Thread(() -> {
                try {
                    if (run(2, A, null, EMPTY, EMPTY)[0].equals("ok:1")) deleted.incrementAndGet();
                } catch (Exception e) { failed.incrementAndGet(); }
            });
            threads[i].start();
        }
        for (Thread t : threads) t.join();
        check(deleted.get() == 1 && failed.get() == 0 && data.isEmpty());
        System.out.println("Android credential framing, authenticated encryption, rollback and concurrent deletion passed");
    }

    public static void main(String[] args) throws Exception { new Probe().test(); }
}
