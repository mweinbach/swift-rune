package dev.rune;

import android.content.Context;
import android.content.res.Configuration;
import android.os.Handler;
import android.os.Looper;
import android.view.View;
import android.view.textservice.SentenceSuggestionsInfo;
import android.view.textservice.SpellCheckerSession;
import android.view.textservice.SuggestionsInfo;
import android.view.textservice.TextInfo;
import android.view.textservice.TextServicesManager;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.Arrays;
import java.util.Locale;
import java.util.WeakHashMap;

/**
 * Android's checker associates callbacks with the Looper that created the
 * session. Keep a single main-thread session for all mounted Rune windows.
 * No Activity or rendering surface is retained across configuration changes.
 */
final class RuneSpellChecker {
    private static final Handler main = new Handler(Looper.getMainLooper());
    private static final WeakHashMap<View, Boolean> clients = new WeakHashMap<>();
    private static final ArrayDeque<Long> requests = new ArrayDeque<>();
    private static final long MASK = 0x7fffffffL;
    private static Context context;
    private static Locale locale;
    private static volatile long generation;
    private static volatile boolean attached;
    private static boolean unavailable;
    private static boolean registered;
    private static SpellCheckerSession session;

    private RuneSpellChecker() {}
    private static native void nativeDeliver(long requestId, int[] spans, String suggestions);

    // Called on the UI thread by both the Activity and embedded view.
    static void resume(View view) {
        if (view == null) return;
        clients.put(view, Boolean.TRUE);
        Context host = view.getContext();
        context = host.getApplicationContext();
        Configuration config = host.getResources().getConfiguration();
        Locale preferred = android.os.Build.VERSION.SDK_INT >= 24
            ? (config.getLocales().isEmpty() ? null : config.getLocales().get(0)) : config.locale;
        if (preferred == null ? locale != null : !preferred.equals(locale)) {
            locale = preferred;
            release();
        }
        unavailable = false;
        attached = true;
    }

    static void detach(View view) {
        if (clients.remove(view) == null || !clients.isEmpty()) return;
        attached = false;
        release();
        context = null;
        locale = null;
    }

    private static void release() {
        generation++;
        requests.clear();
        SpellCheckerSession old = session;
        session = null;
        if (old != null) {
            try { old.cancel(); } catch (RuntimeException ignored) {}
            try { old.close(); } catch (RuntimeException ignored) {}
        }
        // Generation retirement is also a cache boundary on the Swift side.
        if (registered) nativeDeliver(0, null, null);
    }

    // JNI entry from a draw or accessibility thread. Text arrives as real
    // UTF-8, including embedded NULs and supplementary-plane scalars.
    private static boolean check(long id, byte[] utf8, int maxSuggestions) {
        if (!attached || id <= 0 || utf8 == null || utf8.length == 0) return false;
        final String text = new String(utf8, StandardCharsets.UTF_8);
        if (Looper.myLooper() == Looper.getMainLooper()) return submit(id, text, maxSuggestions);
        final long expected = generation;
        return main.post(() -> {
            if (!attached || expected != generation || !submit(id, text, maxSuggestions)) {
                // An asynchronous refusal must clear the Swift pending entry.
                nativeDeliver(id, null, null);
            }
        });
    }

    @SuppressWarnings("deprecation")
    private static boolean submit(long id, String text, int maxSuggestions) {
        registered = true;
        if (unavailable || context == null) return false;
        try {
            if (session != null && session.isSessionDisconnected()) release();
            if (session == null) {
                TextServicesManager manager = (TextServicesManager)
                    context.getSystemService(Context.TEXT_SERVICES_MANAGER_SERVICE);
                if (manager != null) {
                    final long expected = generation;
                    session = manager.newSpellCheckerSession(null, locale,
                        new SpellCheckerSession.SpellCheckerSessionListener() {
                            @Override public void onGetSuggestions(SuggestionsInfo[] results) {}
                            @Override public void onGetSentenceSuggestions(SentenceSuggestionsInfo[] results) {
                                if (expected == generation) answer(results);
                            }
                        }, true);
                }
                if (session == null) { unavailable = true; return false; }
            }
            while (requests.size() >= 64) requests.removeFirst();
            requests.addLast(id);
            TextInfo item = new TextInfo(text, (int)(id & MASK), (int)((id >>> 31) & MASK));
            session.getSentenceSuggestions(new TextInfo[] { item }, Math.max(1, Math.min(5, maxSuggestions)));
            return true;
        } catch (RuntimeException ignored) {
            release();
            return false;
        }
    }

    private static void answer(SentenceSuggestionsInfo[] replies) {
        if (requests.isEmpty()) return;
        SentenceSuggestionsInfo result = null;
        if (replies != null) for (SentenceSuggestionsInfo item : replies) {
            if (item != null) { result = item; break; }
        }
        int count = result == null ? 0 : Math.min(512, Math.max(0, result.getSuggestionsCount()));
        long id = 0;
        for (int i = 0; i < count; i++) {
            SuggestionsInfo info = result.getSuggestionsInfoAt(i);
            if (info == null || (info.getCookie() == 0 && info.getSequence() == 0)) continue;
            id = ((info.getSequence() & MASK) << 31) | (info.getCookie() & MASK);
            if (!requests.remove(id)) return; // Never assign a stale reply to a different field.
            break;
        }
        if (id == 0) id = requests.removeFirst();
        int[] packet = new int[count * 8];
        StringBuilder strings = new StringBuilder();
        int p = 0;
        for (int i = 0; i < count; i++) {
            SuggestionsInfo info = result.getSuggestionsInfoAt(i);
            if (info == null) continue;
            int attrs = info.getSuggestionsAttributes();
            if ((attrs & SuggestionsInfo.RESULT_ATTR_IN_THE_DICTIONARY) != 0 ||
                (attrs & SuggestionsInfo.RESULT_ATTR_LOOKS_LIKE_TYPO) == 0) continue;
            int length = result.getLengthAt(i);
            if (length <= 0) continue;
            packet[p++] = result.getOffsetAt(i);
            packet[p++] = length;
            int n = p++;
            for (int j = 0; j < Math.min(info.getSuggestionsCount(), 5); j++) {
                String suggestion = info.getSuggestionAt(j);
                if (suggestion == null || suggestion.isEmpty() || suggestion.length() > 1048576 - strings.length()) continue;
                strings.append(suggestion);
                packet[n]++;
                packet[p++] = suggestion.length();
            }
        }
        nativeDeliver(id, Arrays.copyOf(packet, p), strings.toString());
    }
}
