package dev.rune;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.database.ContentObserver;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;

/** One clock receiver per live Rune host, never retained while detached. */
final class RuneClockSettings {
    private final Handler main = new Handler(Looper.getMainLooper());
    private BroadcastReceiver receiver;
    private ContentObserver format;
    private Context context;

    static int event(String action) {
        if (Intent.ACTION_TIMEZONE_CHANGED.equals(action)) return 0;
        if (Intent.ACTION_TIME_CHANGED.equals(action)) return 1;
        if (Intent.ACTION_DATE_CHANGED.equals(action)) return 2;
        return -1;
    }

    void start(RuneHostBridge host, Runnable refresh) {
        if (context != null) return;
        Context app = host.hostView().getContext().getApplicationContext();
        if (app == null) return;
        context = app;
        BroadcastReceiver next = new BroadcastReceiver() {
            @Override public void onReceive(Context ignored, Intent intent) {
                int code = event(intent == null ? null : intent.getAction());
                if (code < 0) return;
                Runnable deliver = () -> {
                    if (receiver != this || !host.hostView().isAttachedToWindow()) return;
                    if (code == 1) refresh.run();
                    host.runeAction("clockChanged", code, null);
                };
                if (Looper.myLooper() == main.getLooper()) deliver.run();
                else main.post(deliver);
            }
        };
        IntentFilter filter = new IntentFilter();
        filter.addAction(Intent.ACTION_TIMEZONE_CHANGED);
        filter.addAction(Intent.ACTION_TIME_CHANGED);
        filter.addAction(Intent.ACTION_DATE_CHANGED);
        try {
            if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(next, filter, Context.RECEIVER_NOT_EXPORTED);
            else app.registerReceiver(next, filter);
            receiver = next;
        } catch (RuntimeException unavailable) {
            // Embedded contexts can refuse dynamic broadcast registration.
        }
        ContentObserver observer = new ContentObserver(main) {
            @Override public void onChange(boolean selfChange) {
                if (format == this && host.hostView().isAttachedToWindow()) refresh.run();
            }
        };
        try {
            app.getContentResolver().registerContentObserver(
                Settings.System.getUriFor(Settings.System.TIME_12_24), false, observer);
            format = observer;
        } catch (RuntimeException unavailable) {
            // The initial, resume and configuration snapshots remain available.
        }
    }

    void stop() {
        Context app = context;
        BroadcastReceiver old = receiver;
        ContentObserver observer = format;
        receiver = null;
        format = null;
        context = null;
        if (old != null && app != null) {
            try { app.unregisterReceiver(old); } catch (RuntimeException ignored) {}
        }
        if (observer != null && app != null) {
            try { app.getContentResolver().unregisterContentObserver(observer); } catch (RuntimeException ignored) {}
        }
    }
}
