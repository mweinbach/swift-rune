package dev.rune;

import android.animation.ValueAnimator;
import android.app.UiModeManager;
import android.content.ContentResolver;
import android.content.Context;
import android.database.ContentObserver;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import org.json.JSONException;
import org.json.JSONObject;

/** Accessibility settings independent of the node-provider activation state. */
final class RuneAccessibilitySettings {
    private static final String HIGH_TEXT_CONTRAST = "high_text_contrast_enabled";
    private ContentObserver observer;
    private Runnable removeContrast;
    private int generation;

    void start(Context context, Runnable changed) {
        final int captured = ++generation;
        Runnable refresh = () -> {
            if (generation == captured) changed.run();
        };
        ContentResolver resolver = context.getContentResolver();
        if (resolver != null) {
            ContentObserver callback = new ContentObserver(new Handler(Looper.getMainLooper())) {
                @Override public void onChange(boolean selfChange) { refresh.run(); }
            };
            try {
                resolver.registerContentObserver(Settings.Global.getUriFor(
                        Settings.Global.ANIMATOR_DURATION_SCALE), false, callback);
                observer = callback;
            } catch (RuntimeException ignored) { }
            try {
                resolver.registerContentObserver(Settings.Secure.getUriFor(HIGH_TEXT_CONTRAST), false, callback);
                observer = callback;
            } catch (RuntimeException ignored) { }
        }
        if (Build.VERSION.SDK_INT >= 34) removeContrast = Contrast34.listen(context, refresh);
    }

    void stop(Context context) {
        ++generation;
        if (observer != null) {
            try { context.getContentResolver().unregisterContentObserver(observer); }
            catch (RuntimeException ignored) { }
            observer = null;
        }
        if (removeContrast != null) {
            removeContrast.run();
            removeContrast = null;
        }
    }

    static void append(Context context, JSONObject data) throws JSONException {
        ContentResolver resolver = context.getContentResolver();
        if (resolver != null) {
            try {
                float scale = Settings.Global.getFloat(resolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f);
                if (!Float.isNaN(scale) && !Float.isInfinite(scale)) data.put("animatorScale", scale);
            } catch (RuntimeException ignored) { }
            try { data.put("highTextContrast", Settings.Secure.getInt(resolver, HIGH_TEXT_CONTRAST, 0) != 0); }
            catch (RuntimeException ignored) { }
        }
        if (Build.VERSION.SDK_INT >= 33) {
            try { data.put("animatorsEnabled", ValueAnimator.areAnimatorsEnabled()); }
            catch (RuntimeException | LinkageError ignored) { }
        }
        if (Build.VERSION.SDK_INT >= 34) Contrast34.append(context, data);
    }

    private static final class Contrast34 {
        static void append(Context context, JSONObject data) throws JSONException {
            try {
                UiModeManager manager = context.getSystemService(UiModeManager.class);
                if (manager == null) return;
                float contrast = manager.getContrast();
                if (Float.isFinite(contrast)) data.put("uiContrast", contrast);
            } catch (RuntimeException | LinkageError ignored) { }
        }

        static Runnable listen(Context context, Runnable changed) {
            try {
                UiModeManager manager = context.getSystemService(UiModeManager.class);
                if (manager == null) return null;
                UiModeManager.ContrastChangeListener listener = contrast -> changed.run();
                manager.addContrastChangeListener(context.getMainExecutor(), listener);
                return () -> {
                    try { manager.removeContrastChangeListener(listener); }
                    catch (RuntimeException | LinkageError ignored) { }
                };
            } catch (RuntimeException | LinkageError ignored) { return null; }
        }
    }
}
