package dev.rune;

import android.app.Activity;
import android.app.ActivityManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.os.Build;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.service.notification.StatusBarNotification;
import java.lang.ref.WeakReference;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.Arrays;
import java.util.UUID;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * Notification bridge shared by NativeActivity and embedded Swift hosts.
 * JNI uses the app class loader and UTF-8 bytes so taps can contain arbitrary
 * Unicode and NULs. Keep only the application context and a weak Activity.
 */
public final class RuneNotifications {
    private static final String POST = "android.permission.POST_NOTIFICATIONS";
    private static final int REQUEST_CODE = 0x5257;
    private static final String PREFS = "dev.rune.notify";
    private static final String REQUESTED = "post_notifications_requested";
    private static final String SILENT = "rune.notifications.silent";
    private static final String DEFAULT = "rune.notifications.default";
    private static final String URGENT = "rune.notifications.urgent";
    private static final String URGENT_SILENT = "rune.notifications.urgent.silent";
    private static final String ID = "dev.rune.notify.NOTIFICATION_ID";
    private static final String PAYLOAD = "dev.rune.notify.NOTIFICATION_PAYLOAD";
    private static final String ACTION = "dev.rune.notify.NOTIFICATION_ACTION";
    private static final String NONCE = "dev.rune.notify.NOTIFICATION_NONCE";

    private static volatile Context app;
    private static volatile WeakReference<Activity> activity = new WeakReference<>(null);
    private static final ArrayDeque<byte[]> taps = new ArrayDeque<>();
    private static boolean ready;
    private static boolean draining;

    private RuneNotifications() {}

    private static native int deliver(int event, byte[] bytes);

    private static int send(int event, byte[] data) {
        try {
            return deliver(event, data);
        } catch (UnsatisfiedLinkError noHost) {
            return -1;
        }
    }

    private static Activity current() {
        Activity a = activity.get();
        return a != null && !a.isFinishing() && !a.isDestroyed() ? a : null;
    }

    private static NotificationManager manager() {
        return (NotificationManager)app.getSystemService(Context.NOTIFICATION_SERVICE);
    }

    private static SharedPreferences prefs() {
        return app.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    // The low five bits match AndroidNotificationFormat.PermissionProbe.
    private static int probe() {
        int sdk = Build.VERSION.SDK_INT;
        Activity a = current();
        boolean enabled = sdk < 24 || manager().areNotificationsEnabled();
        boolean granted = sdk < 33 || app.checkSelfPermission(POST) == PackageManager.PERMISSION_GRANTED;
        boolean rationale = sdk >= 33 && a != null && a.shouldShowRequestPermissionRationale(POST);
        boolean requested = prefs().getBoolean(REQUESTED, false);
        return (sdk << 5) | (enabled ? 1 : 0) | (granted ? 2 : 0) | (rationale ? 4 : 0)
            | (requested ? 8 : 0) | (a != null ? 16 : 0);
    }

    private static boolean request() {
        final Activity a = current();
        if (a == null || Build.VERSION.SDK_INT < 33) return false;
        a.runOnUiThread(() -> {
            try {
                if (a == current()) {
                    a.requestPermissions(new String[] {POST}, REQUEST_CODE);
                    return;
                }
            } catch (RuntimeException ignored) {}
            send(3, null);
        });
        return true;
    }

    /** Forward Activity permission results. Unrelated request codes are left to the host. */
    public static boolean onRequestPermissionsResult(int code, String[] permissions, int[] grants) {
        if (code != REQUEST_CODE) return false;
        try {
            JSONObject result = new JSONObject();
            result.put("code", code);
            result.put("permissions", new JSONArray(Arrays.asList(permissions)));
            JSONArray values = new JSONArray();
            for (int grant : grants) values.put(grant);
            result.put("grants", values);
            return send(2, result.toString().getBytes(StandardCharsets.UTF_8)) == 1;
        } catch (JSONException | RuntimeException ignored) {
            return send(3, null) == 1;
        }
    }

    private static void channels(String name) {
        if (Build.VERSION.SDK_INT < 26) return;
        NotificationChannel silent = new NotificationChannel(
            SILENT, name + " (Silent)", NotificationManager.IMPORTANCE_LOW);
        silent.setDescription("Silent notifications");
        silent.setSound(null, null);
        silent.enableVibration(false);
        silent.setShowBadge(true);
        NotificationChannel normal = new NotificationChannel(
            DEFAULT, name, NotificationManager.IMPORTANCE_DEFAULT);
        normal.setDescription("Notifications with default sound");
        normal.enableVibration(true);
        normal.setShowBadge(true);
        NotificationChannel urgent = new NotificationChannel(
            URGENT, name + " (Urgent)", NotificationManager.IMPORTANCE_HIGH);
        urgent.setDescription("Time-sensitive and critical notifications");
        urgent.enableVibration(true);
        urgent.setShowBadge(true);
        NotificationChannel urgentSilent = new NotificationChannel(
            URGENT_SILENT, name + " (Urgent, Silent)", NotificationManager.IMPORTANCE_HIGH);
        urgentSilent.setDescription("Silent time-sensitive and critical notifications");
        urgentSilent.setSound(null, null);
        urgentSilent.enableVibration(false);
        urgentSilent.setShowBadge(true);
        manager().createNotificationChannels(Arrays.asList(silent, normal, urgent, urgentSilent));
    }

    private static PendingIntent tap(JSONObject message, String id) throws JSONException {
        Activity a = current();
        Intent intent = a != null ? new Intent(app, a.getClass())
            : app.getPackageManager().getLaunchIntentForPackage(app.getPackageName());
        if (intent == null) return null;
        intent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP
            | (a == null ? Intent.FLAG_ACTIVITY_NEW_TASK : 0));
        if (Build.VERSION.SDK_INT >= 29) intent.setIdentifier(id);
        intent.putExtra(ID, id);
        if (message.has("payload")) intent.putExtra(PAYLOAD, message.getString("payload"));
        intent.putExtra(NONCE, UUID.randomUUID().toString());
        int flags = PendingIntent.FLAG_UPDATE_CURRENT;
        if (Build.VERSION.SDK_INT >= 23) flags |= PendingIntent.FLAG_IMMUTABLE;
        return PendingIntent.getActivity(app, message.getInt("requestCode"), intent, flags);
    }

    private static Bitmap decode(byte[] data) {
        if (data == null || data.length == 0 || data.length > 8 * 1024 * 1024) return null;
        try {
            // A full native parse must agree that both bounds are small,
            // independently of the Rust-compatible Swift header probe.
            BitmapFactory.Options options = new BitmapFactory.Options();
            options.inJustDecodeBounds = true;
            BitmapFactory.decodeByteArray(data, 0, data.length, options);
            if (options.outWidth < 1 || options.outHeight < 1
                    || options.outWidth > 4096 || options.outHeight > 4096) return null;
            options.inJustDecodeBounds = false;
            return BitmapFactory.decodeByteArray(data, 0, data.length, options);
        } catch (RuntimeException | OutOfMemoryError ignored) {
            return null;
        }
    }

    private static byte[] delivered() throws JSONException {
        JSONArray items = new JSONArray();
        if (Build.VERSION.SDK_INT >= 23) {
            for (StatusBarNotification item : manager().getActiveNotifications()) {
                Notification n = item.getNotification();
                String id = item.getTag();
                if (id == null || id.isEmpty()) id = Integer.toString(item.getId());
                CharSequence title = n == null || n.extras == null ? null
                    : n.extras.getCharSequence(Notification.EXTRA_TITLE);
                String group = n == null ? null : n.getGroup();
                JSONObject summary = new JSONObject().put("id", id)
                    .put("title", title == null ? "" : title.toString());
                if (group != null && !group.isEmpty()) summary.put("group", group);
                items.put(summary);
            }
        }
        return items.toString().getBytes(StandardCharsets.UTF_8);
    }

    private static void removeGroup(String group) {
        if (Build.VERSION.SDK_INT < 23 || group == null || group.isEmpty()) return;
        NotificationManager center = manager();
        for (StatusBarNotification item : center.getActiveNotifications()) {
            Notification n = item.getNotification();
            if (n != null && group.equals(n.getGroup())) center.cancel(item.getTag(), item.getId());
        }
    }

    @SuppressWarnings("deprecation")
    private static boolean post(JSONObject message, byte[][] media) throws JSONException {
        if ((probe() & 3) != 3) return false;
        String id = message.getString("id");
        boolean sound = message.getBoolean("sound");
        Notification.Builder builder;
        if (Build.VERSION.SDK_INT >= 26) {
            channels(message.getString("channelName"));
            builder = new Notification.Builder(app, message.optString("channel", sound ? DEFAULT : SILENT));
            long timeout = message.optLong("timeoutMS", 0);
            if (timeout > 0) builder.setTimeoutAfter(timeout);
        } else {
            builder = new Notification.Builder(app);
            builder.setPriority(message.optInt("priority",
                sound ? Notification.PRIORITY_DEFAULT : Notification.PRIORITY_LOW));
            builder.setDefaults(sound ? Notification.DEFAULT_SOUND : 0);
            if (!sound) builder.setSound(null);
        }
        builder.setContentTitle(message.getString("title"))
            .setContentText(message.getString("body"))
            .setSmallIcon(message.getInt("icon"))
            .setAutoCancel(true);
        String group = message.optString("group", "");
        if (Build.VERSION.SDK_INT >= 20 && !group.isEmpty()) builder.setGroup(group);
        if (media != null && media.length >= 2) {
            Bitmap avatar = decode(media[0]);
            if (avatar != null) builder.setLargeIcon(avatar);
            Bitmap hero = decode(media[1]);
            if (hero != null) {
                Notification.BigPictureStyle style = new Notification.BigPictureStyle().bigPicture(hero);
                String summary = message.optString("body", "");
                if (!summary.isEmpty()) style.setSummaryText(summary);
                builder.setStyle(style);
            }
        }
        PendingIntent pending = tap(message, id);
        if (pending != null) builder.setContentIntent(pending);
        manager().notify(id, 0, builder.build());
        return true;
    }

    private static boolean focused() {
        Activity a = current();
        if (a != null) return a.hasWindowFocus();
        ActivityManager.RunningAppProcessInfo state = new ActivityManager.RunningAppProcessInfo();
        ActivityManager.getMyMemoryState(state);
        return state.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND;
    }

    // NativeActivity can be cold-launched before the Swift notification service
    // exists. Keep a bounded queue only across this bridge lifetime boundary.
    // A handler may re-enter this method. Never call Swift while holding a lock.
    private static boolean enqueue(byte[] item) {
        synchronized (taps) {
            if (item == null) ready = true;
            else {
                if (taps.size() >= 32) taps.remove();
                taps.add(item);
            }
            if (!ready || draining) return true;
            draining = true;
        }
        boolean result = true;
        for (;;) {
            byte[] next;
            synchronized (taps) {
                next = taps.poll();
                if (next == null) {
                    draining = false;
                    return result;
                }
            }
            int delivered = send(1, next);
            if (next == item) result = delivered == 1;
        }
    }

    /** Forward launch and new intents. Consumed extras cannot replay on recreation. */
    public static boolean handleIntent(Intent intent, boolean recreated) {
        if (intent == null) return false;
        byte[] bytes;
        try {
            synchronized (intent) {
                if (!intent.hasExtra(PAYLOAD) && !intent.hasExtra(ID)) return false;
                try {
                    if (recreated || (intent.getFlags() & Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) {
                        return false;
                    }
                    JSONObject event = new JSONObject();
                    String data = intent.getStringExtra(PAYLOAD);
                    if (intent.hasExtra(PAYLOAD) && (data == null || data.length() > 65536)) return false;
                    event.put("payload", data);
                    event.put("id", intent.getStringExtra(ID));
                    event.put("action", intent.getStringExtra(ACTION));
                    event.put("nonce", intent.getStringExtra(NONCE));
                    event.put("flags", intent.getFlags());
                    bytes = event.toString().getBytes(StandardCharsets.UTF_8);
                } finally {
                    intent.removeExtra(PAYLOAD);
                    intent.removeExtra(ID);
                    intent.removeExtra(ACTION);
                    intent.removeExtra(NONCE);
                }
            }
        } catch (JSONException | RuntimeException malformed) {
            return false;
        }
        return enqueue(bytes);
    }

    // RuneNotifyAndroidOperation, see RuneNotifyAndroid.h.
    static int dispatch(int operation, byte[] data, Object object) {
        try {
            if (operation == 0) {
                Context context = (Context)object;
                Context application = context.getApplicationContext();
                if (application == null && context instanceof Activity) return 0;
                app = application != null ? application : context;
                if (context instanceof Activity) activity = new WeakReference<>((Activity)context);
                return 1;
            }
            if (app == null) return -1;
            switch (operation) {
                case 1:
                    activity = new WeakReference<>((Activity)object);
                    return 1;
                case 2: return probe();
                case 3: return request() ? 1 : 0;
                case 4: prefs().edit().putBoolean(REQUESTED, true).apply(); return 1;
                case 5:
                    return post(new JSONObject(new String(data, StandardCharsets.UTF_8)),
                        object instanceof byte[][] ? (byte[][])object : null) ? 1 : 0;
                case 6: {
                    JSONArray ids = new JSONArray(new String(data, StandardCharsets.UTF_8));
                    for (int i = 0; i < ids.length(); i++) manager().cancel(ids.getString(i), 0);
                    return 1;
                }
                case 7: return focused() ? 1 : 0;
                case 8: {
                    Activity a = current();
                    Intent intent = object != null ? (Intent)object : a != null ? a.getIntent() : null;
                    return handleIntent(intent, false) ? 1 : 0;
                }
                case 9:
                    enqueue(null);
                    channels(new String(data, StandardCharsets.UTF_8));
                    return 1;
                case 10: return 1;
                case 11:
                    if (object == activity.get()) activity.clear();
                    return 1;
                case 12: return app.getApplicationInfo().icon;
                case 13: return android.R.drawable.sym_def_app_icon;
                case 14: removeGroup(new String(data, StandardCharsets.UTF_8)); return 1;
                case 15:
                    if (!(object instanceof byte[][]) || ((byte[][])object).length == 0) return 0;
                    ((byte[][])object)[0] = delivered();
                    return 1;
                default: return -1;
            }
        } catch (JSONException | RuntimeException unavailable) {
            return -1;
        }
    }
}
