package dev.rune;

import android.content.Context;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.content.res.TypedArray;
import android.os.Build;
import android.view.WindowManager;
import java.util.function.Consumer;
import org.json.JSONException;
import org.json.JSONArray;
import org.json.JSONObject;

/** Mobile appearance and alternative-input preferences for each Rune window. */
final class RuneHostSettings {
    private final RuneHostBridge host;
    private final RuneDisplayFeatures features;
    private final RuneClockSettings clock = new RuneClockSettings();
    private boolean listening;
    private Runnable removeBlur;
    private final RuneAccessibilitySettings accessibility = new RuneAccessibilitySettings();

    RuneHostSettings(RuneHostBridge host) {
        this.host = host;
        features = new RuneDisplayFeatures(host);
    }

    void start() {
        if (listening) return;
        listening = true;
        Context context = host.hostView().getContext();
        accessibility.start(context, () -> refresh(context.getResources().getConfiguration()));
        refresh(context.getResources().getConfiguration());
        features.start();
        clock.start(host, () -> refresh(null));
        if (Build.VERSION.SDK_INT >= 31) {
            removeBlur = Blur31.listen(context, enabled -> {
                if (listening) publish(context.getResources().getConfiguration(), enabled);
            });
        }
    }

    void stop() {
        listening = false;
        clock.stop();
        features.stop();
        accessibility.stop(host.hostView().getContext());
        if (removeBlur != null) {
            removeBlur.run();
            removeBlur = null;
        }
    }

    void refresh(Configuration configuration) {
        Context context = host.hostView().getContext();
        publish(configuration == null ? context.getResources().getConfiguration() : configuration,
                Build.VERSION.SDK_INT >= 31 ? Blur31.enabled(context) : null);
    }

    private void publish(Configuration configuration, Boolean blur) {
        Context context = host.hostView().getContext();
        boolean tv = (configuration.uiMode & Configuration.UI_MODE_TYPE_MASK) == Configuration.UI_MODE_TYPE_TELEVISION;
        boolean touch = !tv && (configuration.touchscreen != Configuration.TOUCHSCREEN_NOTOUCH ||
                context.getPackageManager().hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN));
        float scale = configuration.fontScale;
        try {
            JSONObject data = new JSONObject();
            data.put("touch", touch);
            data.put("is24Hour", android.text.format.DateFormat.is24HourFormat(context));
            RuneAccessibilitySettings.append(context, data);
            JSONArray languages = new JSONArray();
            if (Build.VERSION.SDK_INT >= 33) AppLanguages33.append(context, languages);
            if (Build.VERSION.SDK_INT >= 24) {
                for (int i = 0; i < configuration.getLocales().size(); i++) {
                    languages.put(configuration.getLocales().get(i).toLanguageTag());
                }
            } else if (configuration.locale != null) {
                languages.put(configuration.locale.toLanguageTag());
            }
            data.put("languages", languages);
            data.put("fontScale", scale > 0 && !Float.isInfinite(scale) ? scale : 1.0f);
            if (blur != null) data.put("blurEnabled", blur);
            TypedArray colors = context.obtainStyledAttributes(
                    new int[] { android.R.attr.colorAccent, android.R.attr.textColorHighlight });
            try {
                if (colors.hasValue(0)) data.put("accent", colors.getColor(0, 0));
                if (colors.hasValue(1)) data.put("selection", colors.getColor(1, 0));
            } finally { colors.recycle(); }
            host.runeAction("systemSettings", -1, data);
        } catch (JSONException ignored) { }
    }

    private static final class AppLanguages33 {
        static void append(Context context, JSONArray languages) {
            try {
                android.app.LocaleManager manager = context.getSystemService(android.app.LocaleManager.class);
                if (manager == null) return;
                android.os.LocaleList locales = manager.getApplicationLocales();
                for (int i = 0; i < locales.size(); i++) languages.put(locales.get(i).toLanguageTag());
            } catch (RuntimeException ignored) {
                // A restricted host may offer only Configuration.locales.
            }
        }
    }

    private static final class Blur31 {
        static Boolean enabled(Context context) {
            try {
                WindowManager wm = context.getSystemService(WindowManager.class);
                return wm == null ? null : wm.isCrossWindowBlurEnabled();
            } catch (RuntimeException | LinkageError unsupported) { return null; }
        }

        static Runnable listen(Context context, Consumer<Boolean> listener) {
            try {
                WindowManager wm = context.getSystemService(WindowManager.class);
                if (wm == null) return null;
                wm.addCrossWindowBlurEnabledListener(listener);
                return () -> {
                    try { wm.removeCrossWindowBlurEnabledListener(listener); }
                    catch (RuntimeException | LinkageError ignored) { }
                };
            } catch (RuntimeException | LinkageError unsupported) { return null; }
        }
    }
}
