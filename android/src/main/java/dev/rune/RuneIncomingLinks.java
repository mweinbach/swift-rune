package dev.rune;

import android.content.Intent;
import java.nio.charset.StandardCharsets;
import org.json.JSONException;
import org.json.JSONObject;

/** NativeActivity and embedded windows share the same ACTION_VIEW filter. */
final class RuneIncomingLinks {
    private RuneIncomingLinks() {}

    static boolean deliver(RuneHostBridge host, Intent intent, boolean created, boolean recreated) {
        if (host == null || intent == null || recreated || !Intent.ACTION_VIEW.equals(intent.getAction()) ||
            (intent.getFlags() & Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return false;
        String data = intent.getDataString();
        // Bound the JNI handoff and reject unpaired UTF-16 rather than
        // silently substituting question marks during the UTF-8 conversion.
        if (data == null || data.isEmpty() || data.length() > 32768 ||
            !StandardCharsets.UTF_8.newEncoder().canEncode(data)) return false;
        try {
            JSONObject payload = new JSONObject().put("created", created).put("recreated", recreated)
                    .put("action", intent.getAction()).put("flags", intent.getFlags()).put("data", data);
            return host.runeAction("incomingUrl", -1, payload);
        } catch (JSONException invalid) { return false; }
    }
}
