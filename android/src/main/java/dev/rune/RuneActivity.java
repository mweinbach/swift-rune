package dev.rune;

import android.app.NativeActivity;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.os.Bundle;
import android.util.Log;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.WindowManager;
import android.view.accessibility.AccessibilityManager;
import android.view.accessibility.AccessibilityNodeProvider;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;
import java.nio.charset.StandardCharsets;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** A NativeActivity with a virtual accessibility hierarchy and a system IME connection. */
public class RuneActivity extends NativeActivity {
    public static final String EXTRA_INSPECT_SOCKET = "dev.rune.INSPECT_SOCKET";
    private long peer;
    private static final java.util.concurrent.atomic.AtomicLong generations =
        new java.util.concurrent.atomic.AtomicLong();

    // Do not retain an Activity, Context, View or pending Intent here. The
    // generation identifies a bounded, in-process native host lease only.
    private static final class Retained {
        final long token;
        final Long picker;
        final long credential;
        Retained(long token, Long picker, long credential) {
            this.token = token;
            this.picker = picker;
            this.credential = credential;
        }
    }
    private Retained incoming;
    private Retained outgoing;

    @SuppressWarnings("deprecation")
    @Override public Object onRetainNonConfigurationInstance() {
        if (peer == 0) return null;
        if (outgoing == null) {
            long token;
            do { token = generations.incrementAndGet(); } while (token == 0);
            outgoing = new Retained(token, documents.pendingRequest(), presence.pendingCredential());
        }
        return outgoing;
    }

    // NativeActivity invokes the attachment code inside super.onCreate and
    // retires its original native host synchronously in super.onDestroy.
    final long runeActivityToken(boolean attaching) {
        if (attaching) return incoming == null ? 0 : incoming.token;
        return outgoing != null && isChangingConfigurations() ? outgoing.token : 0;
    }

    final void runeActivityClaimed(long token) {
        if (incoming == null || incoming.token != token) return;
        documents.restoreRequest(incoming.picker);
        presence.restoreCredential(incoming.credential);
        savedState.clear();
        incoming = null;
    }

    private Runnable removeBackCallback;
    private RuneNetwork network;
    private int hostOptions;
    private final RuneSecureWindow secureWindow = new RuneSecureWindow();
    private final RunePointerIcon cursor = new RunePointerIcon();
    private boolean hostStarted;
    private final RuneUserPresence presence = new RuneUserPresence(this);
    private final RuneDocumentPicker documents =
        new RuneDocumentPicker(answer -> runeAction("filePick", -1, answer));
    // Called synchronously over the same peer used for editor actions.
    private final RuneSavedState savedState = new RuneSavedState();
    final byte[] takeRuneSavedState() { return savedState.take(); }
    final void publishRuneSavedState(byte[] bytes) { savedState.accept(bytes); }

    private RuneView runeView;
    private RuneHostSettings settings;
    private AccessibilityManager manager;
    private final AccessibilityManager.AccessibilityStateChangeListener observing = new AccessibilityManager.AccessibilityStateChangeListener() {
        @Override public void onAccessibilityStateChanged(boolean enabled) {
            if (runeView != null) runeAction("refresh", -1, null);
        }
    };

    @SuppressWarnings("deprecation")
    @Override protected void onCreate(Bundle state) {
        Object retained = getLastNonConfigurationInstance();
        if (retained instanceof Retained) incoming = (Retained) retained;
        // NativeActivity can call Swift during super.onCreate. Discard a
        // restored notification intent before that first application turn.
        if (state != null) RuneNotifications.handleIntent(getIntent(), true);
        if (state != null) savedState.stage(state.getByteArray(RuneSavedState.KEY));
        super.onCreate(state);
        incoming = null;
        configureEdgeToEdge();
        if (state == null) RuneNotifications.handleIntent(getIntent(), false);
        manager = (AccessibilityManager)getSystemService(ACCESSIBILITY_SERVICE);
        runeView = new RuneView(this);
        settings = new RuneHostSettings(runeView);
        network = new RuneNetwork(runeView);
        // Keep the window's NativeActivity surface and input queue. This transparent
        // sibling supplies editor/accessibility APIs while all drawing stays native.
        addContentView(runeView, new ViewGroup.LayoutParams(-1, -1));
        manager.addAccessibilityStateChangeListener(observing);
        if (state == null) configureInspectSocketFromIntent(getIntent());
        RuneIncomingLinks.deliver(runeView, getIntent(), true, state != null);
        if (state == null) dispatchShareIntent(getIntent());
        runeAction("refresh", -1, null);
    }

    private void configureInspectSocketFromIntent(Intent intent) {
        if (peer == 0 || intent == null ||
            (getApplicationInfo().flags & android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) == 0 ||
            (intent.getFlags() & Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return;
        String endpoint = intent.getStringExtra(EXTRA_INSPECT_SOCKET);
        if (endpoint == null || endpoint.isEmpty()) return;
        // The Swift host validates the address and checks the developer build
        // a second time before opening any socket. No process-global opt-in.
        nativeRuneAction(peer, "inspectSocket", -1, endpoint.getBytes(StandardCharsets.UTF_8));
    }

    @SuppressWarnings("deprecation")
    private void configureEdgeToEdge() {
        getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING);
        if (Build.VERSION.SDK_INT >= 30) {
            getWindow().setDecorFitsSystemWindows(false);
        } else {
            getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);
        }
        getWindow().setStatusBarColor(android.graphics.Color.TRANSPARENT);
        getWindow().setNavigationBarColor(android.graphics.Color.TRANSPARENT);
    }

    private void handleRuneBack() {
        if (!runeAction("back", -1, null)) onUnhandledBack();
    }

    protected void onUnhandledBack() {
        if (!isTaskRoot() || !moveTaskToBack(true)) finish();
    }

    @SuppressWarnings("deprecation")
    @Override public void onBackPressed() { handleRuneBack(); }

    final void setRuneHostOptions(int flags) {
        hostOptions = flags;
        syncHostOptions();
    }

    private void syncHostOptions() {
        // NativeActivity owns the drawing surface, which is always a child of
        // this Window. Protect it even during super.onCreate, before runeView.
        secureWindow.apply(getWindow(), peer != 0 && (hostOptions & 4) != 0);
        boolean available = peer != 0 && runeView != null && !isDestroyed();
        if (available) cursor.sync(runeView, hostOptions >>> 8);
        if (network != null) network.watch(available && hostStarted && (hostOptions & 2) != 0);
        if (available && (hostOptions & 1) != 0 && getWindow().getDecorView().isAttachedToWindow()) {
            if (removeBackCallback == null)
                removeBackCallback = RunePredictiveBack.install(this, runeView, this::handleRuneBack);
        } else unregisterBackCallback();
    }

    private void unregisterBackCallback() {
        if (removeBackCallback == null) return;
        Runnable remove = removeBackCallback;
        removeBackCallback = null;
        remove.run();
    }

    @Override public void onAttachedToWindow() {
        super.onAttachedToWindow();
        syncHostOptions();
    }

    @Override public void onDetachedFromWindow() {
        unregisterBackCallback();
        super.onDetachedFromWindow();
    }

    final float runeDisplayHz() {
        android.view.Display display = runeView == null ? null : runeView.getDisplay();
        return display == null ? 0f : display.getRefreshRate();
    }

    // Use the current View and system touch-feedback preference. Do not
    // request VIBRATE permission or override user haptic settings.
    final void performHaptic(int constant) {
        if (runeView != null) runeView.performHapticFeedback(constant);
    }

    final void startRuneDocumentPick(long id, byte[] options) {
        documents.launch(id, options, (request, intent) ->
            startActivityForResult(intent, RuneDocumentPicker.REQUEST_CODE));
    }

    final void showRunePresence(long requestID, byte[] options) {
        presence.launch(requestID, options);
    }

    /** Override if the application handles selected share intents itself. */
    protected boolean dispatchShareIntent(Intent intent) {
        return RuneIncomingShares.deliver(runeView, intent, false, false);
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        RuneNotifications.handleIntent(intent, false);
        RuneIncomingLinks.deliver(runeView, intent, false, false);
        dispatchShareIntent(intent);
    }

    @Override public void onRequestPermissionsResult(int code, String[] permissions, int[] grants) {
        if (!RuneNotifications.onRequestPermissionsResult(code, permissions, grants)) {
            super.onRequestPermissionsResult(code, permissions, grants);
        }
    }

    @Override public void onTrimMemory(int level) {
        super.onTrimMemory(level);
        runeAction("trimMemory", level, null);
    }

    @Override public void onLowMemory() {
        super.onLowMemory();
        runeAction("trimMemory", 80, null);
    }

    @Override protected void onSaveInstanceState(Bundle out) {
        super.onSaveInstanceState(out);
        byte[] bytes = savedState.save(() -> runeAction("saveState", 0, null));
        if (bytes != null) out.putByteArray(RuneSavedState.KEY, bytes);
        else out.remove(RuneSavedState.KEY);
    }

    @Override protected void onStart() {
        super.onStart();
        settings.start();
        hostStarted = true;
        syncHostOptions();
    }

    @Override protected void onResume() {
        super.onResume();
        if (settings != null) settings.refresh(null);
        RuneSpellChecker.resume(runeView);
    }

    @Override public void onConfigurationChanged(android.content.res.Configuration configuration) {
        super.onConfigurationChanged(configuration);
        RuneSpellChecker.resume(runeView);
        if (settings != null) settings.refresh(configuration);
    }

    @Override protected void onStop() {
        hostStarted = false;
        if (network != null) network.stop();
        settings.stop();
        super.onStop();
    }

    @Override protected void onPause() {
        presence.onPause();
        super.onPause();
    }

    @Override protected void onActivityResult(int code, int result, Intent data) {
        if (documents.activityResult(code, result, data)) return;
        if (!presence.onActivityResult(code, result)) super.onActivityResult(code, result, data);
    }

    @Override protected void onDestroy() {
        RuneSpellChecker.detach(runeView);
        savedState.clear();
        hostStarted = false;
        if (network != null) network.stop();
        unregisterBackCallback();
        if (settings != null) settings.stop();
        if (runeView != null) runeView.selectionUI.dismiss();
        documents.clear();
        if (isChangingConfigurations() && outgoing != null)
            presence.detachForConfigChange();
        else presence.onDestroy();
        if (manager != null) manager.removeAccessibilityStateChangeListener(observing);
        super.onDestroy();
        peer = 0;
        secureWindow.release();
    }

    // Registered at NativeActivity startup, including for apps with arbitrary Swift library names.
    private native boolean nativeRuneAction(long peer, String op, int id, byte[] json);
    final Class<?> runeHostClass() { return RuneActivity.class; }
    final void setRunePeer(long p) {
        peer = p;
        if (p == 0) setRuneHostOptions(0);
    }
    final boolean isRuneReaderActive() { return runeView != null && manager != null && manager.isEnabled(); }

    final boolean runeAction(String op, int id, JSONObject args) {
        return peer != 0 && nativeRuneAction(peer, op, id, args == null ? null : args.toString().getBytes(StandardCharsets.UTF_8));
    }

    final void updateRuneSnapshot(boolean tree, byte[] bytes) {
        if (runeView == null) return;
        try {
            JSONObject data = new JSONObject(new String(bytes, StandardCharsets.UTF_8));
            if (tree) runeView.nodes.update(data);
            else if (data.has("selection")) runeView.selectionUI.update(data.getJSONObject("selection"));
            else runeView.field.update(data);
        } catch (JSONException failure) {
            Log.e("SwiftRune", "Invalid semantic snapshot", failure);
        }
    }

    static final class RuneView extends View implements RuneHostBridge {
        final RuneActivity activity;
        final RuneNodes nodes;
        final RuneField field;
        final RuneSelectionOverlay selectionUI;
        RuneView(RuneActivity context) {
            super(context);
            activity = context;
            nodes = new RuneNodes(this);
            field = new RuneField(this);
            selectionUI = new RuneSelectionOverlay(this);
            setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_YES);
            setFocusableInTouchMode(true);
        }
        private Runnable removeImeAnimation;
        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            if (Build.VERSION.SDK_INT >= 30 && removeImeAnimation == null)
                removeImeAnimation = RuneImeAnimation.attach(this);
        }
        @Override protected void onDetachedFromWindow() {
            if (removeImeAnimation != null) {
                removeImeAnimation.run();
                removeImeAnimation = null;
            }
            field.deactivate();
            selectionUI.dismiss();
            super.onDetachedFromWindow();
        }
        @SuppressWarnings("deprecation")
        @Override public WindowInsets onApplyWindowInsets(WindowInsets insets) {
            if (Build.VERSION.SDK_INT >= 30) return Insets30.publish(this, insets);
            publishInsets(insets.getSystemWindowInsetTop(), insets.getSystemWindowInsetRight(),
                insets.getSystemWindowInsetBottom(), insets.getSystemWindowInsetLeft(), 0);
            return insets.consumeSystemWindowInsets();
        }

        private void publishInsets(int top, int right, int bottom, int left, int keyboard) {
            try {
                JSONArray safe = new JSONArray().put(top).put(right).put(bottom).put(left);
                runeAction("windowInsets", -1, new JSONObject().put("safe", safe).put("ime", keyboard)
                    .put("density", getResources().getDisplayMetrics().density));
            } catch (JSONException error) {
                Log.e("SwiftRune", "Unable to publish Android window insets", error);
            }
        }

        @android.annotation.TargetApi(30)
        private static final class Insets30 {
            static WindowInsets publish(RuneView view, WindowInsets insets) {
                android.graphics.Insets bars = insets.getInsets(WindowInsets.Type.systemBars()
                    | WindowInsets.Type.displayCutout());
                android.graphics.Insets ime = insets.getInsets(WindowInsets.Type.ime());
                view.publishInsets(bars.top, bars.right, bars.bottom, bars.left, ime.bottom);
                return WindowInsets.CONSUMED;
            }
        }

        @Override public AccessibilityNodeProvider getAccessibilityNodeProvider() { return nodes; }
        @Override public boolean dispatchHoverEvent(MotionEvent ev) {
            return nodes.hover(ev) || super.dispatchHoverEvent(ev);
        }
        @android.annotation.TargetApi(26)
        @Override public void onProvideAutofillVirtualStructure(android.view.ViewStructure structure, int flags) {
            super.onProvideAutofillVirtualStructure(structure, flags);
            if (field != null) field.provideAutofill(structure);
        }

        @android.annotation.TargetApi(26)
        @Override public void autofill(android.util.SparseArray<android.view.autofill.AutofillValue> values) {
            if (field != null) field.autofill(values);
        }

        @android.annotation.TargetApi(26)
        @Override public void autofill(android.view.autofill.AutofillValue value) {
            if (field != null) field.autofill(value);
        }

        @Override public boolean onCheckIsTextEditor() { return field != null && field.active(); }
        @Override public InputConnection onCreateInputConnection(EditorInfo info) { return field.connect(info); }
        @Override public View hostView() { return this; }
        @Override public InputMethodManager ime() { return (InputMethodManager)getContext().getSystemService(Context.INPUT_METHOD_SERVICE); }
        @Override public boolean runePayload(String op, int id, byte[] bytes) {
            return activity.peer != 0 && activity.nativeRuneAction(activity.peer, op, id, bytes);
        }
        @Override public boolean runeAction(String op, int id, JSONObject args) { return activity.runeAction(op, id, args); }
        @Override public boolean isRuneReaderActive() { return activity.isRuneReaderActive(); }
        @Override public boolean clearFocusOnEditorBlur() { return true; }
    }
}
