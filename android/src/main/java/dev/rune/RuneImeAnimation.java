package dev.rune;

import android.annotation.TargetApi;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowInsetsAnimation;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Set;

/** Kept in a separate class so API 24–29 never need to resolve the API 30 callback. */
@TargetApi(30)
final class RuneImeAnimation extends WindowInsetsAnimation.Callback {
    private final RuneHostBridge host;
    private final View view;
    private final Set<WindowInsetsAnimation> active =
        Collections.newSetFromMap(new IdentityHashMap<WindowInsetsAnimation, Boolean>());
    private boolean prepared, disposed;
    private final Runnable reconcile;
    private final Runnable arm;

    static Runnable attach(RuneHostBridge host) {
        RuneImeAnimation callback = new RuneImeAnimation(host);
        callback.view.setWindowInsetsAnimationCallback(callback);
        return callback::detach;
    }

    private RuneImeAnimation(RuneHostBridge host) {
        super(DISPATCH_MODE_CONTINUE_ON_SUBTREE);
        this.host = host;
        view = host.hostView();
        // Some IMEs are cancelled between onPrepare and onStart. Wait until
        // the next pre-draw and let its animation callbacks run first.
        reconcile = () -> {
            if (!prepared || disposed) return;
            prepared = false;
            host.runeAction("imeAnimationCancelPrepare", 0, null);
            if (active.isEmpty()) view.requestApplyInsets();
        };
        arm = () -> {
            if (!disposed && prepared) view.post(reconcile);
        };
    }

    private void clearPrepare() {
        prepared = false;
        view.removeCallbacks(arm);
        view.removeCallbacks(reconcile);
    }

    private boolean isIme(WindowInsetsAnimation animation) {
        return (animation.getTypeMask() & WindowInsets.Type.ime()) != 0;
    }

    private void step(String op, int keyboardPx) {
        byte[] data = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN)
            .putInt(keyboardPx).putFloat(view.getResources().getDisplayMetrics().density).array();
        host.runePayload(op, 0, data);
    }

    @Override public void onPrepare(WindowInsetsAnimation animation) {
        if (disposed || !isIme(animation)) return;
        clearPrepare();
        prepared = true;
        host.runeAction("imeAnimationPrepare", 0, null);
        view.postOnAnimation(arm);
    }

    @Override public WindowInsetsAnimation.Bounds onStart(WindowInsetsAnimation animation,
                                                         WindowInsetsAnimation.Bounds bounds) {
        if (!disposed && isIme(animation)) {
            clearPrepare();
            if (active.add(animation)) host.runeAction("imeAnimationStart", 0, null);
        }
        return bounds;
    }

    @Override public WindowInsets onProgress(WindowInsets insets, List<WindowInsetsAnimation> running) {
        if (!disposed) {
            for (WindowInsetsAnimation animation : running) {
                if (isIme(animation)) {
                    step("imeAnimationProgress", Math.max(0, insets.getInsets(WindowInsets.Type.ime()).bottom));
                    break;
                }
            }
        }
        return insets;
    }

    @Override public void onEnd(WindowInsetsAnimation animation) {
        if (disposed || !isIme(animation)) return;
        if (active.remove(animation)) {
            step("imeAnimationEnd", -1);
        } else if (prepared) {
            clearPrepare();
            host.runeAction("imeAnimationCancelPrepare", 0, null);
        } else return;
        if (active.isEmpty() && !prepared) view.requestApplyInsets();
    }

    private void detach() {
        if (disposed) return;
        disposed = true;
        view.setWindowInsetsAnimationCallback(null);
        boolean cancel = prepared;
        clearPrepare();
        if (cancel) host.runeAction("imeAnimationCancelPrepare", 0, null);
        for (int i = 0; i < active.size(); i++) step("imeAnimationEnd", -1);
        active.clear();
    }
}
