package dev.rune;

import android.app.Activity;
import android.content.Context;
import android.content.ContextWrapper;
import android.graphics.Rect;
import android.os.Looper;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.util.List;
import java.util.function.Consumer;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * Optional Window Extensions listener. This path also works on hosts that
 * have no AndroidX dependency or a vendor-supplied extensions API.
 */
final class RuneDisplayFeatures {
    private static final String ROOT = "androidx.window.extensions.";
    private final RuneHostBridge host;
    private Binding binding;
    private Object listener;
    private long generation;

    RuneDisplayFeatures(RuneHostBridge host) { this.host = host; }

    private static Activity owner(Context context) {
        for (int depth = 0; depth < 32 && context instanceof ContextWrapper; depth++) {
            if (context instanceof Activity) return (Activity)context;
            context = ((ContextWrapper)context).getBaseContext();
        }
        return null;
    }

    private static final class Binding {
        final Object component;
        final Class<?> consumer, fold;
        final Method add, remove, features, bounds, type, state;

        Binding(ClassLoader loader, Object component, Class<?> consumer, Class<?> owner)
                throws ReflectiveOperationException {
            this.component = component;
            this.consumer = consumer;
            add = component.getClass().getMethod("addWindowLayoutInfoListener", owner, consumer);
            remove = component.getClass().getMethod("removeWindowLayoutInfoListener", consumer);
            Class<?> info = Class.forName(ROOT + "layout.WindowLayoutInfo", false, loader);
            fold = Class.forName(ROOT + "layout.FoldingFeature", false, loader);
            features = info.getMethod("getDisplayFeatures");
            bounds = fold.getMethod("getBounds");
            type = fold.getMethod("getType");
            state = fold.getMethod("getState");
        }

        static Binding open(Activity activity) throws ReflectiveOperationException {
            ClassLoader loader = activity.getClassLoader();
            Class<?> provider = Class.forName(ROOT + "WindowExtensionsProvider", false, loader);
            Object extensions = provider.getMethod("getWindowExtensions").invoke(null);
            if (extensions == null) return null;
            Object component = extensions.getClass().getMethod("getWindowLayoutComponent").invoke(extensions);
            if (component == null) return null;
            try {
                Class<?> callback = Class.forName(ROOT + "core.util.function.Consumer", false, loader);
                try { return new Binding(loader, component, callback, Context.class); }
                catch (NoSuchMethodException unavailable) {
                    return new Binding(loader, component, callback, Activity.class);
                }
            } catch (ReflectiveOperationException | LinkageError unavailable) {
                return new Binding(loader, component, Consumer.class, Activity.class);
            }
        }

        JSONArray pack(Object info) throws ReflectiveOperationException {
            Object raw = features.invoke(info);
            JSONArray values = new JSONArray();
            if (!(raw instanceof List<?>)) return values;
            for (Object item : (List<?>)raw) {
                if (!fold.isInstance(item)) continue;
                Object rectangle = bounds.invoke(item);
                Object kind = type.invoke(item), posture = state.invoke(item);
                if (!(rectangle instanceof Rect) || !(kind instanceof Integer) || !(posture instanceof Integer)) continue;
                Rect r = (Rect)rectangle;
                values.put(r.left).put(r.top).put(r.right).put(r.bottom).put((int)kind).put((int)posture);
            }
            return values;
        }
    }

    void start() {
        if (listener != null) return;
        Activity activity = owner(host.hostView().getContext());
        if (activity == null) return;
        try {
            Binding selected = Binding.open(activity);
            if (selected == null) return;
            final long ticket = ++generation;
            Object callback = Proxy.newProxyInstance(activity.getClassLoader(),
                new Class<?>[] { selected.consumer }, (proxy, method, args) -> {
                    switch (method.getName()) {
                        case "accept":
                            if (args != null && args.length == 1 && args[0] != null)
                                receive(selected, args[0], ticket);
                            return null;
                        case "equals": return args != null && args.length == 1 && proxy == args[0];
                        case "hashCode": return System.identityHashCode(proxy);
                        case "toString": return "dev.rune.RuneDisplayFeatures.Listener";
                        default: return null;
                    }
                });
            binding = selected;
            listener = callback;
            selected.add.invoke(selected.component, activity, callback);
        } catch (ReflectiveOperationException | LinkageError | RuntimeException unavailable) {
            stop();
        }
    }

    private void receive(Binding source, Object info, long ticket) {
        final JSONArray packed;
        try { packed = source.pack(info); }
        catch (ReflectiveOperationException | LinkageError | RuntimeException ignored) { return; }
        Runnable apply = () -> {
            if (listener == null || ticket != generation) return;
            try {
                float scale = host.hostView().getResources().getDisplayMetrics().density;
                JSONObject payload = new JSONObject().put("values", packed).put("density", scale);
                host.runeAction("displayFeatures", -1, payload);
            } catch (JSONException ignored) { }
        };
        if (Looper.myLooper() == Looper.getMainLooper()) apply.run();
        else host.hostView().post(apply);
    }

    void stop() {
        generation++;
        Object old = listener;
        Binding source = binding;
        listener = null;
        binding = null;
        if (old == null || source == null) return;
        try { source.remove.invoke(source.component, old); }
        catch (ReflectiveOperationException | LinkageError | RuntimeException ignored) { }
    }
}
