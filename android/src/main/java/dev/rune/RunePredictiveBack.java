package dev.rune;

import android.os.Build;
import org.json.JSONException;
import org.json.JSONObject;

/** Keep references to API 33 and 34 framework classes out of the older host paths. */
final class RunePredictiveBack {
    static boolean sample(RuneHostBridge bridge, boolean start, int edge, float touchY, float progress) {
        if (!start && (Float.isNaN(progress) || Float.isInfinite(progress))) return false;
        if (Float.isNaN(touchY) || Float.isInfinite(touchY)) touchY = 0;
        try {
            JSONObject args = new JSONObject().put("touchY", touchY);
            if (!start) args.put("progress", progress);
            return bridge.runeAction(start ? "backStarted" : "backProgressed", edge, args);
        } catch (JSONException invalid) {
            return false;
        }
    }

    static Runnable install(RuneActivity activity, RuneHostBridge bridge, Runnable commit) {
        if (Build.VERSION.SDK_INT < 33) return null;
        try { return Api33.install(activity, bridge, commit); }
        catch (RuntimeException unavailable) { return null; }
    }

    private static final class Api33 {
        static Runnable install(RuneActivity activity, RuneHostBridge bridge, Runnable commit) {
            android.window.OnBackInvokedCallback callback;
            if (Build.VERSION.SDK_INT >= 34) callback = Api34.create(bridge, commit);
            else callback = commit::run;
            android.window.OnBackInvokedDispatcher dispatcher = activity.getOnBackInvokedDispatcher();
            dispatcher.registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT, callback);
            return () -> {
                try { dispatcher.unregisterOnBackInvokedCallback(callback); }
                catch (RuntimeException ignored) {}
            };
        }
    }

    private static final class Api34 {
        static android.window.OnBackInvokedCallback create(RuneHostBridge host, Runnable commit) {
            return new android.window.OnBackAnimationCallback() {
                @Override public void onBackStarted(android.window.BackEvent event) {
                    sample(host, true, event.getSwipeEdge(), event.getTouchY(), 0);
                }
                @Override public void onBackProgressed(android.window.BackEvent event) {
                    sample(host, false, event.getSwipeEdge(), event.getTouchY(), event.getProgress());
                }
                @Override public void onBackCancelled() { host.runeAction("backCancelled", -1, null); }
                @Override public void onBackInvoked() { commit.run(); }
            };
        }
    }
}
