package dev.rune;

/** One transaction per Activity or embedded view. Native app creation can
 * consume restored state from inside super.onCreate, before views exist. */
final class RuneSavedState {
    static final String KEY = "dev.rune.saved_state";
    static final int LIMIT = 256 * 1024;
    private byte[] staged;
    private byte[] reply;
    private boolean saving;

    static boolean valid(byte[] data) { return data != null && data.length > 0 && data.length <= LIMIT; }

    void stage(byte[] data) { staged = valid(data) ? data.clone() : null; }
    byte[] take() {
        byte[] result = staged;
        staged = null;
        return result;
    }

    void accept(byte[] data) { if (saving && valid(data)) reply = data; }

    byte[] save(Runnable send) {
        if (saving) return null;
        saving = true;
        try {
            send.run();
            return reply;
        } finally {
            reply = null;
            saving = false;
        }
    }

    void clear() { staged = null; reply = null; }
}
