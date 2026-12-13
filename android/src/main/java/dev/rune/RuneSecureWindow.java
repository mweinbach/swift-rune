package dev.rune;

import android.view.Window;
import static android.view.WindowManager.LayoutParams.FLAG_SECURE;

final class RuneSecureWindow {
    private static final RuneCapturePolicy<Window> policy =
        new RuneCapturePolicy<>(new RuneCapturePolicy.Access<Window>() {
            @Override public boolean secure(Window window) {
                return (window.getAttributes().flags & FLAG_SECURE) != 0;
            }
            @Override public void secure(Window window, boolean enabled) {
                if (enabled) window.addFlags(FLAG_SECURE);
                else window.clearFlags(FLAG_SECURE);
            }
        });

    private final RuneCapturePolicy<Window>.Claim claim = policy.new Claim();
    void apply(Window window, boolean enabled) { claim.apply(window, enabled); }
    void release() { claim.release(); }
}
