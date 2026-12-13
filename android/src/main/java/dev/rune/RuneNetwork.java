package dev.rune;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.os.Build;
import org.json.JSONException;
import org.json.JSONObject;

/** Observe the default network only while the active Rune page reads it.
 * Binder callbacks are delivered on the UI looper and scoped to a registration. */
final class RuneNetwork {
    private final RuneHostBridge host;
    private ConnectivityManager manager;
    private ConnectivityManager.NetworkCallback callback;

    RuneNetwork(RuneHostBridge host) { this.host = host; }

    void watch(boolean enabled) {
        if (!enabled) { stop(); return; }
        if (Build.VERSION.SDK_INT < 24 || callback != null) return;
        try {
            ConnectivityManager cm = (ConnectivityManager) host.hostView().getContext()
                .getSystemService(Context.CONNECTIVITY_SERVICE);
            if (cm == null) return;
            ConnectivityManager.NetworkCallback subscription = new ConnectivityManager.NetworkCallback() {
                @Override public void onAvailable(Network network) { post(this, null, null); }
                @Override public void onLost(Network network) { post(this, null, null); }
                @Override public void onCapabilitiesChanged(Network network, NetworkCapabilities caps) {
                    post(this, network, caps);
                }
            };
            cm.registerDefaultNetworkCallback(subscription);
            manager = cm;
            callback = subscription;
            // A synchronous call into Swift here would reenter the frame that enabled observation.
            post(subscription, null, null);
        } catch (RuntimeException denied) {
            // Hosts may omit ACCESS_NETWORK_STATE. Keep the runtime's unknown route.
        }
    }

    void stop() {
        ConnectivityManager.NetworkCallback old = callback;
        ConnectivityManager cm = manager;
        callback = null;
        manager = null;
        if (old == null || cm == null) return;
        try { cm.unregisterNetworkCallback(old); }
        catch (RuntimeException ignored) {}
    }

    private void post(ConnectivityManager.NetworkCallback expected, Network network, NetworkCapabilities caps) {
        host.hostView().post(() -> {
            if (callback != expected || manager == null) return;
            try {
                Network active = manager.getActiveNetwork();
                NetworkCapabilities current = active == null ? null :
                    active.equals(network) && caps != null ? caps : manager.getNetworkCapabilities(active);
                boolean online = current != null && current.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET);
                boolean expensive = online && !current.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED);
                boolean constrained = online && manager.getRestrictBackgroundStatus() ==
                    ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED;
                int kind = !online ? 1 :
                    current.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ? 4 :
                    current.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ? 2 :
                    current.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ? 3 : 5;
                host.runeAction("network", kind, new JSONObject().put("online", online)
                    .put("expensive", expensive).put("constrained", constrained));
            } catch (JSONException | RuntimeException ignored) {}
        });
    }
}
