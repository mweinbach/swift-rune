package dev.rune;

import java.util.WeakHashMap;

/**
 * Window-wide capture protection is shared by all Rune views in an Activity.
 * Only undo protection that Rune installed, and only after the last claimant
 * leaves. Access is confined to the Android main thread.
 */
final class RuneCapturePolicy<W> {
    interface Access<W> {
        boolean secure(W window);
        void secure(W window, boolean enabled);
    }

    private static final class Lease {
        boolean owns;
        int count;
    }

    private final Access<W> access;
    private final WeakHashMap<W, Lease> claims = new WeakHashMap<>();

    RuneCapturePolicy(Access<W> access) { this.access = access; }

    final class Claim {
        private W held;
        void apply(W window, boolean exclude) {
            if (held != null && (!exclude || held != window)) {
                Lease old = claims.get(held);
                if (--old.count == 0) {
                    if (old.owns) access.secure(held, false);
                    claims.remove(held);
                }
                held = null;
            }
            if (!exclude || window == null) return;
            Lease lease = claims.get(window);
            if (lease == null) {
                lease = new Lease();
                claims.put(window, lease);
            }
            if (!access.secure(window)) {
                access.secure(window, true);
                lease.owns = true;
            }
            if (held == null) {
                held = window;
                lease.count++;
            }
        }

        void release() { apply(null, false); }
    }
}
