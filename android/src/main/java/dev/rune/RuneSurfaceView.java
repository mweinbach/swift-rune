package dev.rune;

import android.app.Activity;
import android.app.Application;
import android.content.Context;
import android.content.ContextWrapper;
import android.content.res.AssetManager;
import android.content.res.Configuration;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.util.AttributeSet;
import android.util.DisplayMetrics;
import android.util.Log;
import android.view.Choreographer;
import android.view.InputDevice;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.view.WindowInsets;
import android.view.accessibility.AccessibilityManager;
import android.view.accessibility.AccessibilityNodeProvider;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;
import java.lang.ref.WeakReference;
import java.nio.charset.StandardCharsets;
import java.util.HashSet;
import java.util.Set;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * Embeddable Android SurfaceView hosting a Rune GPU surface, input dispatch,
 * virtual accessibility tree ({@link RuneNodes}), and system IME bridge ({@link RuneField}).
 *
 * <p>Works inside any Android {@link Activity}, {@code Fragment}, XML layout, {@code ViewGroup},
 * or Jetpack Compose {@code AndroidView(factory = { RuneSurfaceView(it, nativeFactoryName) })}.
 */
public class RuneSurfaceView extends SurfaceView
        implements SurfaceHolder.Callback2, Choreographer.FrameCallback, RuneHostBridge {
    private static final String TAG = "SwiftRune";
    private static final Set<String> LOADED_LIBRARIES = new HashSet<>();

    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final Runnable delayedWakeRunnable = new Runnable() {
        @Override public void run() {
            wakeTimerScheduled = false;
            requestFrameOnMainThread();
        }
    };
    private final Runnable requestFrameRunnable = new Runnable() {
        @Override public void run() {
            requestFrameOnMainThread();
        }
    };
    private final AccessibilityManager.AccessibilityStateChangeListener observingAccessibility =
            new AccessibilityManager.AccessibilityStateChangeListener() {
                @Override public void onAccessibilityStateChanged(boolean enabled) {
                    runeAction("refresh", -1, null);
                }
            };

    private AccessibilityManager accessibilityManager;
    private RuneNodes nodes;
    private RuneField field;
    private RuneSelectionOverlay selectionUI;

    private String libraryName;
    private String factoryName;
    private boolean transparent;
    private boolean disposeOnDetach;
    private boolean forwardWindowInsets;
    private Runnable removeImeAnimation;

    private void syncImeAnimation() {
        if (forwardWindowInsets && attached && !disposed && Build.VERSION.SDK_INT >= 30) {
            if (removeImeAnimation == null) removeImeAnimation = RuneImeAnimation.attach(this);
        } else if (removeImeAnimation != null) {
            removeImeAnimation.run();
            removeImeAnimation = null;
        }
    }
    private boolean hasPendingSafeArea;
    private float pendingTopDp, pendingRightDp, pendingBottomDp, pendingLeftDp;
    private Runnable onCloseListener;

    private long nativeHandle;
    private final RuneHostSettings settings = new RuneHostSettings(this);
    private volatile long semanticPeer;
    private volatile boolean disposed;
    private volatile boolean attached;
    private int hostOptions;
    private final RuneNetwork network = new RuneNetwork(this);
    // SurfaceHolder can be valid before the renderer has a usable EGL surface.
    private boolean surfaceReady;
    private boolean surfaceAttached;
    private int attachMisses;
    private static final int[] ATTACH_RETRY_MS = {50, 100, 200, 400, 500, 500, 500, 500, 500, 500};
    private boolean windowVisible = true;
    private boolean effectiveVisible;
    private boolean windowFocused;
    private boolean accessibilityRegistered;
    private boolean frameScheduled;
    private long frameTargetNanos;
    private int keyWithoutModifiers;
    private boolean wakeTimerScheduled;
    private int surfaceWidth;
    private int surfaceHeight;

    private Application observedApplication;
    private Application.ActivityLifecycleCallbacks activityLifecycleCallbacks;

    public RuneSurfaceView(Context context) {
        super(context);
        init(context, null);
    }

    public RuneSurfaceView(Context context, String nativeFactoryName) {
        super(context);
        this.factoryName = nativeFactoryName;
        init(context, null);
    }

    public RuneSurfaceView(Context context, String nativeLibraryName, String nativeFactoryName) {
        super(context);
        this.libraryName = nativeLibraryName;
        this.factoryName = nativeFactoryName;
        init(context, null);
    }

    public RuneSurfaceView(Context context, AttributeSet attrs) {
        super(context, attrs);
        init(context, attrs);
    }

    public RuneSurfaceView(Context context, AttributeSet attrs, int defStyleAttr) {
        super(context, attrs, defStyleAttr);
        init(context, attrs);
    }

    public RuneSurfaceView(Context context, AttributeSet attrs, int defStyleAttr, int defStyleRes) {
        super(context, attrs, defStyleAttr, defStyleRes);
        init(context, attrs);
    }

    private void init(Context context, AttributeSet attrs) {
        readAttributes(attrs);
        accessibilityManager = (AccessibilityManager) context.getSystemService(Context.ACCESSIBILITY_SERVICE);
        nodes = new RuneNodes(this);
        field = new RuneField(this);
        selectionUI = new RuneSelectionOverlay(this);
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_YES);
        setFocusable(true);
        setFocusableInTouchMode(true);
        getHolder().setFormat(transparent ? PixelFormat.TRANSLUCENT : PixelFormat.RGBA_8888);
        getHolder().addCallback(this);
        if (!isInEditMode() && libraryName != null && !libraryName.isEmpty()) {
            loadLibraryIfNeeded(libraryName);
        }
    }

    private void readAttributes(AttributeSet attrs) {
        if (attrs == null) return;
        int count = attrs.getAttributeCount();
        for (int i = 0; i < count; i++) {
            String name = attrs.getAttributeName(i);
            if ("runeLibrary".equals(name)) {
                libraryName = attrs.getAttributeValue(i);
            } else if ("runeFactory".equals(name)) {
                factoryName = attrs.getAttributeValue(i);
            } else if ("runeTransparent".equals(name)) {
                transparent = attrs.getAttributeBooleanValue(i, false);
            } else if ("runeForwardInsets".equals(name)) {
                forwardWindowInsets = attrs.getAttributeBooleanValue(i, false);
            } else if ("runeDisposeOnDetach".equals(name)) {
                disposeOnDetach = attrs.getAttributeBooleanValue(i, false);
            }
        }
    }

    private static void loadLibraryIfNeeded(String name) {
        if (name == null || name.isEmpty()) return;
        synchronized (LOADED_LIBRARIES) {
            if (LOADED_LIBRARIES.contains(name)) return;
            System.loadLibrary(name);
            LOADED_LIBRARIES.add(name);
        }
    }

    /** Sets the native shared library name (without "lib" prefix or ".so" suffix) to load before creating the view. */
    public void setNativeLibrary(String libraryName) {
        this.libraryName = libraryName;
        if (!isInEditMode() && libraryName != null && !libraryName.isEmpty()) {
            loadLibraryIfNeeded(libraryName);
        }
    }

    /** Sets the native factory symbol or registered Swift view name. Attaches immediately if already in a window. */
    public void setFactoryName(String factoryName) {
        this.factoryName = factoryName;
        if (!isInEditMode() && !disposed && nativeHandle == 0 && (attached || surfaceReady)) {
            ensureNativeHost();
            syncHostStateAfterAttach();
        }
    }

    public String getFactoryName() {
        return factoryName;
    }

    // SurfaceHolder.setFormat can synchronously fire surface callbacks.
    // Let nativeCreate finish installing the handle before notifying it.
    private void requestSurfaceTranslucentFromNative() {
        if (transparent || disposed) return;
        long requestedHandle = nativeHandle;
        mainHandler.post(() -> {
            if (!disposed && nativeHandle != 0 && (requestedHandle == 0 || requestedHandle == nativeHandle)) {
                setSurfaceTranslucent(true);
            }
        });
    }

    /** Configures whether the backing SurfaceHolder requests a translucent pixel format. */
    public void setTransparent(boolean transparent) {
        setSurfaceTranslucent(transparent);
    }

    /**
     * Called by native code (UI thread) when the active window requests a translucent surface
     * ({@code WindowOptions { transparent: true }}) or returns to an opaque one (#3036).
     */
    public void setSurfaceTranslucent(boolean translucent) {
        if (this.transparent == translucent) return;
        this.transparent = translucent;
        getHolder().setFormat(translucent ? PixelFormat.TRANSLUCENT : PixelFormat.OPAQUE);
    }

    /** When true, detaching this view from a window immediately disposes the native Rune runtime instead of pausing it. */
    public void setDisposeOnDetach(boolean disposeOnDetach) {
        this.disposeOnDetach = disposeOnDetach;
    }

    /** When true, system bar and display cutout WindowInsets are forwarded as Rune safe-area insets in logical DP. */
    public void setForwardWindowInsets(boolean forwardWindowInsets) {
        this.forwardWindowInsets = forwardWindowInsets;
        syncImeAnimation();
        if (forwardWindowInsets && attached) {
            requestApplyInsets();
        }
    }

    /** Manually supplies safe-area insets in logical DP to the embedded Rune runtime. */
    public void setSafeAreaInsets(float topDp, float rightDp, float bottomDp, float leftDp) {
        pendingTopDp = topDp;
        pendingRightDp = rightDp;
        pendingBottomDp = bottomDp;
        pendingLeftDp = leftDp;
        hasPendingSafeArea = true;
        if (!isInEditMode() && !disposed && nativeHandle != 0) {
            nativeOnSafeAreaInsetsChanged(nativeHandle, topDp, rightDp, bottomDp, leftDp);
            requestFrame();
        }
    }

    /** Installs a callback invoked when the embedded Rune UI requests closing or quitting. */
    public void setOnCloseListener(Runnable listener) {
        this.onCloseListener = listener;
    }

    /** Returns the native RuneAndroidSurface handle, creating it lazily if a factory name is configured. */
    public long getNativeHandle() {
        if (!isInEditMode() && !disposed) {
            ensureNativeHost();
        }
        return nativeHandle;
    }

    /** Attaches a native RuneAndroidSurface handle created externally via custom JNI. */
    public void attachNativeHandle(long handle) {
        if (disposed || isInEditMode() || handle == 0) return;
        if (nativeHandle != 0 && nativeHandle != handle) {
            nativeDestroy(nativeHandle);
        }
        if (nativeHandle != handle) {
            surfaceAttached = false;
            attachMisses = 0;
        }
        nativeHandle = handle;
        syncHostStateAfterAttach();
    }

    public boolean isDisposed() {
        return disposed;
    }

    /** Schedules a frame on the next Choreographer VSync. Safe to call from any thread. */
    public void requestFrame() {
        if (disposed || isInEditMode()) return;
        if (Looper.myLooper() == Looper.getMainLooper()) {
            requestFrameOnMainThread();
        } else {
            mainHandler.post(requestFrameRunnable);
        }
    }

    private void requestFrameOnMainThread() {
        if (disposed || !surfaceReady || !effectiveVisible || nativeHandle == 0) return;
        cancelDelayedWake();
        postChoreographerFrame();
    }

    private void postChoreographerFrame() {
        if (frameScheduled || disposed || !surfaceReady || !effectiveVisible || nativeHandle == 0) return;
        frameScheduled = true;
        Choreographer.getInstance().postFrameCallback(this);
    }

    private void scheduleDelayedWake(long delayMs) {
        cancelDelayedWake();
        wakeTimerScheduled = true;
        mainHandler.postDelayed(delayedWakeRunnable, delayMs);
    }

    private void cancelDelayedWake() {
        if (wakeTimerScheduled) {
            mainHandler.removeCallbacks(delayedWakeRunnable);
            wakeTimerScheduled = false;
        }
    }

    private void cancelFrameCallbacks() {
        cancelDelayedWake();
        mainHandler.removeCallbacks(requestFrameRunnable);
        if (frameScheduled) {
            Choreographer.getInstance().removeFrameCallback(this);
            frameScheduled = false;
        }
    }

    private void ensureNativeHost() {
        if (disposed || isInEditMode() || nativeHandle != 0) return;
        if (factoryName == null || factoryName.isEmpty()) return;
        try {
            if (libraryName != null && !libraryName.isEmpty()) {
                loadLibraryIfNeeded(libraryName);
            }
            Context appContext = getContext().getApplicationContext();
            if (appContext == null) appContext = getContext();
            AssetManager assets = appContext.getAssets();
            nativeHandle = nativeCreate(
                    appContext,
                    assets,
                    factoryName,
                    currentDensityDpi(),
                    currentDensity(),
                    isNightMode()
            );
            if (nativeHandle == 0) {
                Log.e(TAG, "Failed to initialize RuneSurfaceView factory '" + factoryName + "'");
                return;
            }
            if (hasPendingSafeArea) {
                nativeOnSafeAreaInsetsChanged(
                        nativeHandle, pendingTopDp, pendingRightDp, pendingBottomDp, pendingLeftDp
                );
            }
        } catch (UnsatisfiedLinkError error) {
            Log.e(TAG, "Native library missing for RuneSurfaceView factory '" + factoryName + "'", error);
        }
    }

    private boolean attachSurface(Surface surface) {
        if (disposed || !surfaceReady || nativeHandle == 0 || surface == null || !surface.isValid()) return false;
        if (!surfaceAttached) {
            surfaceAttached = nativeOnSurfaceCreated(nativeHandle, surface);
            if (surfaceAttached) attachMisses = 0;
        }
        return surfaceAttached;
    }

    private void syncHostStateAfterAttach() {
        if (nativeHandle == 0 || disposed) return;
        if (hasPendingSafeArea) {
            nativeOnSafeAreaInsetsChanged(
                    nativeHandle, pendingTopDp, pendingRightDp, pendingBottomDp, pendingLeftDp
            );
        }
        Surface surface = getHolder().getSurface();
        if (attachSurface(surface)) {
            int w = surfaceWidth > 0 ? surfaceWidth : getWidth();
            int h = surfaceHeight > 0 ? surfaceHeight : getHeight();
            if (w > 0 && h > 0) {
                nativeOnSurfaceChanged(nativeHandle, surface, w, h, currentDensity(), isNightMode());
            }
        }
        syncVisibility();
        if (windowFocused) {
            nativeOnFocusChanged(nativeHandle, true);
        }
        if (isRuneReaderActive()) {
            runeAction("refresh", -1, null);
        }
        requestFrameOnMainThread();
    }

    private void syncVisibility() {
        boolean visible = !disposed && attached && windowVisible && isShown();
        if (visible == effectiveVisible) return;
        effectiveVisible = visible;
        if (nativeHandle == 0) return;
        nativeOnVisibilityChanged(nativeHandle, visible);
        if (!visible) {
            cancelFrameCallbacks();
            nativeOnSuspendInput(nativeHandle);
        } else if (surfaceReady) {
            attachMisses = 0;
            attachSurface(getHolder().getSurface());
            requestFrameOnMainThread();
        }
    }

    private int currentDensityDpi() {
        Configuration config = getResources().getConfiguration();
        if (config != null && config.densityDpi != Configuration.DENSITY_DPI_UNDEFINED && config.densityDpi > 0) {
            return config.densityDpi;
        }
        DisplayMetrics metrics = getResources().getDisplayMetrics();
        return metrics != null && metrics.densityDpi > 0 ? metrics.densityDpi : DisplayMetrics.DENSITY_MEDIUM;
    }

    private float currentDensity() {
        DisplayMetrics metrics = getResources().getDisplayMetrics();
        if (metrics != null && metrics.density > 0f) {
            return metrics.density;
        }
        return currentDensityDpi() / 160.0f;
    }

    private boolean isNightMode() {
        Configuration config = getResources().getConfiguration();
        return config != null && (config.uiMode & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
    }

    private static Activity findHostingActivity(Context context) {
        Context current = context;
        while (current instanceof ContextWrapper) {
            if (current instanceof Activity) {
                return (Activity) current;
            }
            current = ((ContextWrapper) current).getBaseContext();
        }
        return null;
    }

    private void registerActivityCleanup() {
        if (activityLifecycleCallbacks != null) return;
        final Activity hostActivity = findHostingActivity(getContext());
        if (hostActivity == null) return;
        Application app = hostActivity.getApplication();
        if (app == null) return;
        final WeakReference<Activity> activityRef = new WeakReference<>(hostActivity);
        observedApplication = app;
        activityLifecycleCallbacks = new Application.ActivityLifecycleCallbacks() {
            @Override public void onActivityCreated(Activity activity, Bundle savedInstanceState) {}
            @Override public void onActivityStarted(Activity activity) {}
            @Override public void onActivityResumed(Activity activity) {
                if (activity == activityRef.get() && attached && !disposed)
                    RuneSpellChecker.resume(RuneSurfaceView.this);
            }
            @Override public void onActivityPaused(Activity activity) {}
            @Override public void onActivityStopped(Activity activity) {}
            @Override public void onActivitySaveInstanceState(Activity activity, Bundle outState) {}
            @Override public void onActivityDestroyed(Activity activity) {
                Activity target = activityRef.get();
                if (target == null || activity == target) {
                    dispose();
                }
            }
        };
        app.registerActivityLifecycleCallbacks(activityLifecycleCallbacks);
    }

    private void unregisterActivityCleanup() {
        if (observedApplication != null && activityLifecycleCallbacks != null) {
            observedApplication.unregisterActivityLifecycleCallbacks(activityLifecycleCallbacks);
        }
        observedApplication = null;
        activityLifecycleCallbacks = null;
    }

    // MARK: - View & Window Lifecycle

    @Override protected void onAttachedToWindow() {
        super.onAttachedToWindow();
        if (isInEditMode() || disposed) return;
        attached = true;
        syncImeAnimation();
        RuneSpellChecker.resume(this);
        windowVisible = getWindowVisibility() == VISIBLE;
        registerActivityCleanup();
        if (accessibilityManager != null && !accessibilityRegistered) {
            accessibilityManager.addAccessibilityStateChangeListener(observingAccessibility);
            accessibilityRegistered = true;
        }
        ensureNativeHost();
        if (nativeHandle != 0) {
            nativeOnConfigurationChanged(nativeHandle, currentDensityDpi(), currentDensity(), isNightMode());
        }
        settings.start();
        syncMemoryRegistration();
        syncHostOptions();
        if (forwardWindowInsets) {
            requestApplyInsets();
        }
        syncVisibility();
        if (hasWindowFocus() && !windowFocused) {
            windowFocused = true;
            if (nativeHandle != 0) {
                nativeOnFocusChanged(nativeHandle, true);
            }
        }
        if (isRuneReaderActive()) {
            runeAction("refresh", -1, null);
        }
        if (surfaceReady) {
            requestFrameOnMainThread();
        }
    }

    private boolean autoRegisterMemoryCallbacks = true;
    private android.content.Context memoryContext;
    private final android.content.ComponentCallbacks2 memoryCallbacks = new android.content.ComponentCallbacks2() {
        @Override public void onConfigurationChanged(android.content.res.Configuration config) {}
        @Override public void onTrimMemory(int level) { RuneSurfaceView.this.onTrimMemory(level); }
        @Override public void onLowMemory() { RuneSurfaceView.this.onLowMemory(); }
    };

    /** Disable when the embedding Activity forwards memory pressure explicitly. */
    public final void setAutoRegisterMemoryCallbacks(boolean enabled) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post(() -> setAutoRegisterMemoryCallbacks(enabled));
            return;
        }
        autoRegisterMemoryCallbacks = enabled;
        syncMemoryRegistration();
    }

    public final boolean getAutoRegisterMemoryCallbacks() { return autoRegisterMemoryCallbacks; }

    private void syncMemoryRegistration() {
        if (autoRegisterMemoryCallbacks && attached && !disposed) {
            if (memoryContext == null) {
                android.content.Context context = getContext().getApplicationContext();
                if (context == null) context = getContext();
                context.registerComponentCallbacks(memoryCallbacks);
                memoryContext = context;
            }
        } else if (memoryContext != null) {
            memoryContext.unregisterComponentCallbacks(memoryCallbacks);
            memoryContext = null;
        }
    }

    /** Handles ComponentCallbacks2 levels, including while stopped. */
    public final void onTrimMemory(int level) {
        if (!attached || disposed) return;
        if (Looper.myLooper() != Looper.getMainLooper()) {
            final long peer = semanticPeer;
            mainHandler.post(() -> {
                if (attached && !disposed && peer == semanticPeer) runeAction("trimMemory", level, null);
            });
        } else {
            runeAction("trimMemory", level, null);
        }
    }

    public final void onLowMemory() { onTrimMemory(80); }

    @Override protected void onDetachedFromWindow() {
        RuneSpellChecker.detach(this);
        settings.stop();
        network.stop();
        attached = false;
        syncImeAnimation();
        secureWindow.release();
        syncMemoryRegistration();
        cancelFrameCallbacks();
        if (accessibilityManager != null && accessibilityRegistered) {
            accessibilityManager.removeAccessibilityStateChangeListener(observingAccessibility);
            accessibilityRegistered = false;
        }
        if (selectionUI != null) selectionUI.dismiss();
        if (field != null) {
            field.deactivate();
        }
        if (nativeHandle != 0) {
            if (windowFocused) {
                windowFocused = false;
                nativeOnFocusChanged(nativeHandle, false);
            }
            if (effectiveVisible) {
                effectiveVisible = false;
                nativeOnVisibilityChanged(nativeHandle, false);
            }
            nativeOnSuspendInput(nativeHandle);
        } else {
            windowFocused = false;
            effectiveVisible = false;
        }
        super.onDetachedFromWindow();
        Activity hostActivity = findHostingActivity(getContext());
        if (disposeOnDetach || (hostActivity != null && (hostActivity.isFinishing() || hostActivity.isDestroyed()))) {
            dispose();
        }
    }

    @Override protected void onVisibilityChanged(View changedView, int visibility) {
        super.onVisibilityChanged(changedView, visibility);
        if (!isInEditMode() && !disposed) {
            syncVisibility();
        }
    }

    @Override protected void onWindowVisibilityChanged(int visibility) {
        super.onWindowVisibilityChanged(visibility);
        windowVisible = (visibility == VISIBLE);
        if (!isInEditMode() && !disposed) {
            syncVisibility();
        }
    }

    @Override public void onWindowFocusChanged(boolean hasWindowFocus) {
        super.onWindowFocusChanged(hasWindowFocus);
        windowFocused = hasWindowFocus;
        if (hasWindowFocus && attached && !disposed) settings.refresh(null);
        if (isInEditMode() || disposed || nativeHandle == 0) return;
        nativeOnFocusChanged(nativeHandle, hasWindowFocus);
        if (!hasWindowFocus) {
            nativeOnSuspendInput(nativeHandle);
        } else if (surfaceReady && effectiveVisible) {
            requestFrameOnMainThread();
        }
    }

    @Override protected void onFocusChanged(boolean gainFocus, int direction, Rect previouslyFocusedRect) {
        super.onFocusChanged(gainFocus, direction, previouslyFocusedRect);
        if (!gainFocus) {
            if (field != null) field.deactivate();
            if (!isInEditMode() && !disposed && nativeHandle != 0) {
                nativeOnSuspendInput(nativeHandle);
            }
        }
    }

    @Override protected void onConfigurationChanged(Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        if (attached && !disposed) RuneSpellChecker.resume(this);
        if (isInEditMode() || disposed || nativeHandle == 0) return;
        int dpi = (newConfig != null && newConfig.densityDpi != Configuration.DENSITY_DPI_UNDEFINED && newConfig.densityDpi > 0)
                ? newConfig.densityDpi
                : currentDensityDpi();
        float density = dpi > 0 ? dpi / 160.0f : currentDensity();
        boolean dark = newConfig != null
                ? (newConfig.uiMode & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
                : isNightMode();
        nativeOnConfigurationChanged(nativeHandle, dpi, density, dark);
        settings.refresh(newConfig);
        requestFrameOnMainThread();
    }

    @Override public WindowInsets onApplyWindowInsets(WindowInsets insets) {
        if (forwardWindowInsets && insets != null && !isInEditMode() && !disposed) {
            int[] px = new int[5];
            if (Build.VERSION.SDK_INT >= 30) {
                InsetsApi30.read(insets, px);
            } else {
                readLegacyInsets(insets, px);
            }
            float scale = Math.max(0.5f, currentDensity());
            setSafeAreaInsets(px[0] / scale, px[1] / scale, px[2] / scale, px[3] / scale);
            if (Build.VERSION.SDK_INT >= 30) {
                try {
                    org.json.JSONArray safe = new org.json.JSONArray().put(px[0]).put(px[1]).put(px[2]).put(px[3]);
                    runeAction("windowInsets", -1, new JSONObject().put("safe", safe)
                        .put("ime", px[4]).put("density", scale));
                } catch (org.json.JSONException error) {
                    Log.e("SwiftRune", "Unable to publish embedded keyboard inset", error);
                }
            }
        }
        return super.onApplyWindowInsets(insets);
    }

    @SuppressWarnings("deprecation")
    private static void readLegacyInsets(WindowInsets insets, int[] out) {
        out[0] = insets.getSystemWindowInsetTop();
        out[1] = insets.getSystemWindowInsetRight();
        out[2] = insets.getSystemWindowInsetBottom();
        out[3] = insets.getSystemWindowInsetLeft();
    }

    // Keep API 30 WindowInsets.Type references out of the main class verified on API 24.
    private static final class InsetsApi30 {
        static void read(WindowInsets insets, int[] out) {
            android.graphics.Insets bars = insets.getInsets(
                    WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout()
            );
            out[0] = bars.top;
            out[1] = bars.right;
            out[2] = bars.bottom;
            out[3] = bars.left;
            out[4] = insets.getInsets(WindowInsets.Type.ime()).bottom;
        }
    }

    /** Permanently releases the EGL context/surface, native runtime, and accessibility/IME bridges. */
    public void dispose() {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post(new Runnable() {
                @Override public void run() {
                    dispose();
                }
            });
            return;
        }
        if (disposed) return;
        disposed = true;
        savedState.clear();
        RuneSpellChecker.detach(this);
        settings.stop();
        network.stop();
        documents.clear();
        documentLauncher = null;
        attached = false;
        syncImeAnimation();
        secureWindow.release();
        syncMemoryRegistration();
        surfaceReady = false;
        surfaceAttached = false;
        attachMisses = 0;
        effectiveVisible = false;
        windowFocused = false;
        cancelFrameCallbacks();
        getHolder().removeCallback(this);
        if (accessibilityManager != null && accessibilityRegistered) {
            accessibilityManager.removeAccessibilityStateChangeListener(observingAccessibility);
            accessibilityRegistered = false;
        }
        unregisterActivityCleanup();
        if (selectionUI != null) selectionUI.dismiss();
        if (field != null) {
            field.deactivate();
        }
        semanticPeer = 0;
        long handle = nativeHandle;
        nativeHandle = 0;
        if (handle != 0) {
            nativeDestroy(handle);
        }
    }

    // MARK: - SurfaceHolder.Callback

    @Override public void surfaceCreated(SurfaceHolder holder) {
        if (isInEditMode() || disposed) return;
        surfaceReady = true;
        surfaceAttached = false;
        attachMisses = 0;
        ensureNativeHost();
        if (attachSurface(holder.getSurface())) {
            nativeOnConfigurationChanged(nativeHandle, currentDensityDpi(), currentDensity(), isNightMode());
        }
        syncVisibility();
        requestFrameOnMainThread();
    }

    @Override public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {
        if (isInEditMode() || disposed) return;
        surfaceWidth = width;
        surfaceHeight = height;
        surfaceReady = true;
        attachMisses = 0;
        ensureNativeHost();
        Surface surface = holder.getSurface();
        if (attachSurface(surface)) {
            nativeOnSurfaceChanged(nativeHandle, surface, width, height, currentDensity(), isNightMode());
        }
        syncVisibility();
        requestFrameOnMainThread();
    }

    @Override public void surfaceRedrawNeeded(SurfaceHolder holder) {
        if (isInEditMode() || disposed) return;
        if (!surfaceAttached && holder.getSurface() != null && holder.getSurface().isValid()) {
            surfaceCreated(holder);
        } else {
            requestFrameOnMainThread();
        }
    }

    @Override public void surfaceDestroyed(SurfaceHolder holder) {
        surfaceReady = false;
        surfaceAttached = false;
        attachMisses = 0;
        cancelFrameCallbacks();
        if (nativeHandle != 0) {
            nativeOnSuspendInput(nativeHandle);
            nativeOnSurfaceDestroyed(nativeHandle);
        }
    }

    // MARK: - Choreographer.FrameCallback

    @Override public void doFrame(long frameTimeNanos) {
        frameScheduled = false;
        if (disposed || !surfaceReady || !effectiveVisible || nativeHandle == 0) return;
        int w = surfaceWidth > 0 ? surfaceWidth : getWidth();
        int h = surfaceHeight > 0 ? surfaceHeight : getHeight();
        if (w <= 0 || h <= 0 || !attachSurface(getHolder().getSurface())) {
            if (attachMisses < ATTACH_RETRY_MS.length) scheduleDelayedWake(ATTACH_RETRY_MS[attachMisses++]);
            return;
        }

        double delay;
        frameTargetNanos = frameTimeNanos;
        try {
            delay = nativeDrawFrame(nativeHandle, w, h, currentDensity(), isNightMode());
        } finally {
            frameTargetNanos = 0L;
        }
        if (disposed || !surfaceReady || !effectiveVisible || nativeHandle == 0) return;
        if (Double.isNaN(delay) || Double.isInfinite(delay)) return;
        if (delay == 0.0) {
            postChoreographerFrame();
        } else if (delay > 0.0) {
            double clamped = Math.min(delay, 86400.0);
            long delayMs = Math.max(1L, Math.round(clamped * 1000.0));
            scheduleDelayedWake(delayMs);
        }
    }

    // MARK: - Touch, Pointer, Hover, Scroll, and Key Input

    @Override public boolean onTouchEvent(MotionEvent event) {
        if (isInEditMode() || disposed || nativeHandle == 0) {
            return super.onTouchEvent(event);
        }
        int masked = event.getActionMasked();
        if (masked == MotionEvent.ACTION_DOWN && !hasFocus()) {
            requestFocus();
        }
        if (masked == MotionEvent.ACTION_UP) {
            performClick();
        }
        if (dispatchMotion(event)) {
            requestFrameOnMainThread();
            return true;
        }
        return super.onTouchEvent(event);
    }

    @Override public boolean performClick() {
        super.performClick();
        return true;
    }

    @Override public boolean dispatchHoverEvent(MotionEvent event) {
        if (nodes != null && nodes.hover(event)) return true;
        return super.dispatchHoverEvent(event);
    }

    @Override public boolean onHoverEvent(MotionEvent event) {
        if (isInEditMode() || disposed || nativeHandle == 0) {
            return super.onHoverEvent(event);
        }
        if (dispatchMotion(event)) {
            requestFrameOnMainThread();
            return true;
        }
        return super.onHoverEvent(event);
    }

    @Override public boolean onGenericMotionEvent(MotionEvent event) {
        if (isInEditMode() || disposed || nativeHandle == 0) {
            return super.onGenericMotionEvent(event);
        }
        int action = event.getActionMasked();
        if (action == MotionEvent.ACTION_SCROLL
                || action == MotionEvent.ACTION_BUTTON_PRESS || action == MotionEvent.ACTION_BUTTON_RELEASE
                || action == MotionEvent.ACTION_HOVER_MOVE
                || action == MotionEvent.ACTION_HOVER_ENTER
                || action == MotionEvent.ACTION_HOVER_EXIT) {
            if (dispatchMotion(event)) {
                requestFrameOnMainThread();
                return true;
            }
        }
        return super.onGenericMotionEvent(event);
    }

    private boolean dispatchMotion(MotionEvent event) {
        int action = event.getActionMasked();
        int count = event.getPointerCount();
        int first = event.getActionIndex();
        int end = first + 1;
        if (action == MotionEvent.ACTION_MOVE || action == MotionEvent.ACTION_CANCEL) {
            first = 0;
            end = count;
        }
        if (action == MotionEvent.ACTION_POINTER_DOWN) {
            action = MotionEvent.ACTION_DOWN;
        } else if (action == MotionEvent.ACTION_POINTER_UP) {
            action = MotionEvent.ACTION_UP;
        }
        if (action > MotionEvent.ACTION_BUTTON_RELEASE || end > count) {
            return false;
        }
        int rawButtons = event.getButtonState();
        int meta = event.getMetaState();
        int samples = action == MotionEvent.ACTION_MOVE ? event.getHistorySize() : 0;
        for (int sample = 0; sample <= samples; sample++) {
            boolean historical = sample < samples;
            for (int i = first; i < end; i++) {
                int tool = event.getToolType(i);
                boolean mouse = tool == MotionEvent.TOOL_TYPE_MOUSE
                        || (action == MotionEvent.ACTION_SCROLL && event.isFromSource(InputDevice.SOURCE_CLASS_POINTER));
                boolean edge = action == MotionEvent.ACTION_BUTTON_PRESS || action == MotionEvent.ACTION_BUTTON_RELEASE;
                if (edge && !mouse) return false;
                int buttons = edge ? event.getActionButton() : rawButtons;
                nativeOnMotion(
                        nativeHandle, action, event.getPointerId(i), mouse, buttons, meta,
                        historical ? event.getHistoricalX(i, sample) : event.getX(i),
                        historical ? event.getHistoricalY(i, sample) : event.getY(i),
                        event.getAxisValue(MotionEvent.AXIS_HSCROLL, i),
                        event.getAxisValue(MotionEvent.AXIS_VSCROLL, i),
                        event.getFlags(), tool,
                        historical ? event.getHistoricalPressure(i, sample) : event.getPressure(i),
                        historical ? event.getHistoricalAxisValue(MotionEvent.AXIS_TILT, i, sample)
                                   : event.getAxisValue(MotionEvent.AXIS_TILT, i),
                        historical ? event.getHistoricalOrientation(i, sample) : event.getOrientation(i),
                        historical ? event.getHistoricalTouchMajor(i, sample) : event.getTouchMajor(i),
                        historical ? event.getHistoricalTouchMinor(i, sample) : event.getTouchMinor(i),
                        historical ? event.getHistoricalEventTime(sample) : event.getEventTime()
                );
            }
        }
        return true;
    }

    private boolean dispatchRuneKey(int action, int code, KeyEvent event) {
        int previous = keyWithoutModifiers;
        keyWithoutModifiers = event.getUnicodeChar(0);
        try {
            int meta = event.getMetaState();
            return nativeOnKey(nativeHandle, action, code, meta, event.getRepeatCount(), event.getUnicodeChar(meta));
        } finally {
            keyWithoutModifiers = previous;
        }
    }

    @Override public boolean onKeyDown(int keyCode, KeyEvent event) {
        if (isInEditMode() || disposed || nativeHandle == 0) {
            return super.onKeyDown(keyCode, event);
        }
        boolean handled = dispatchRuneKey(KeyEvent.ACTION_DOWN, keyCode, event);
        if (handled) {
            requestFrameOnMainThread();
            return true;
        }
        return super.onKeyDown(keyCode, event);
    }

    @Override public boolean onKeyUp(int keyCode, KeyEvent event) {
        if (isInEditMode() || disposed || nativeHandle == 0) {
            return super.onKeyUp(keyCode, event);
        }
        boolean handled = dispatchRuneKey(KeyEvent.ACTION_UP, keyCode, event);
        if (handled) {
            requestFrameOnMainThread();
            return true;
        }
        return super.onKeyUp(keyCode, event);
    }

    @SuppressWarnings("deprecation")
    @Override public boolean onKeyMultiple(int keyCode, int repeatCount, KeyEvent event) {
        if (isInEditMode() || disposed || nativeHandle == 0) {
            return super.onKeyMultiple(keyCode, repeatCount, event);
        }
        if (keyCode == KeyEvent.KEYCODE_UNKNOWN && event != null) {
            String chars = event.getCharacters();
            if (chars != null && !chars.isEmpty()) {
                boolean any = false;
                int meta = event.getMetaState();
                for (int i = 0; i < chars.length(); ) {
                    int cp = chars.codePointAt(i);
                    boolean down = nativeOnKey(nativeHandle, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_UNKNOWN, meta, 0, cp);
                    boolean up = nativeOnKey(nativeHandle, KeyEvent.ACTION_UP, KeyEvent.KEYCODE_UNKNOWN, meta, 0, cp);
                    any = any || down || up;
                    i += Character.charCount(cp);
                }
                if (any) {
                    requestFrameOnMainThread();
                    return true;
                }
            }
        }
        return super.onKeyMultiple(keyCode, repeatCount, event);
    }

    // MARK: - Accessibility & IME (RuneNodes / RuneField)

    @Override public AccessibilityNodeProvider getAccessibilityNodeProvider() {
        return nodes;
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

    @Override public boolean onCheckIsTextEditor() {
        return field != null && field.active();
    }

    @Override public InputConnection onCreateInputConnection(EditorInfo outAttrs) {
        return field != null ? field.connect(outAttrs) : null;
    }

    @Override public final View hostView() {
        return this;
    }

    @Override public final InputMethodManager ime() {
        return (InputMethodManager) getContext().getSystemService(Context.INPUT_METHOD_SERVICE);
    }

    // Called synchronously over the same peer used for editor actions.
    private final RuneSavedState savedState = new RuneSavedState();
    final byte[] takeRuneSavedState() { return savedState.take(); }
    final void publishRuneSavedState(byte[] bytes) { savedState.accept(bytes); }

    /** Call on the main looper before saving the embedding Activity. */
    public final byte[] saveInstanceState() {
        if (disposed || Looper.myLooper() != Looper.getMainLooper()) return null;
        return savedState.save(() -> runeAction("saveState", 0, null));
    }

    /** May be called before the first surface is attached or while live. */
    public final void restoreSavedState(byte[] bytes) {
        if (disposed || Looper.myLooper() != Looper.getMainLooper()) return;
        if (semanticPeer == 0) {
            savedState.stage(bytes);
        } else if (RuneSavedState.valid(bytes) &&
                   nativeRuneAction(semanticPeer, "restoreState", 0, bytes)) {
            requestFrame();
        }
    }

    @Override public final boolean runeAction(String op, int id, JSONObject args) {
        if (semanticPeer == 0 || disposed) return false;
        byte[] payload = args == null ? null : args.toString().getBytes(StandardCharsets.UTF_8);
        return runePayload(op, id, payload);
    }

    @Override public final boolean runePayload(String op, int id, byte[] payload) {
        if (semanticPeer == 0 || disposed) return false;
        boolean handled = nativeRuneAction(semanticPeer, op, id, payload);
        if (handled) {
            requestFrame();
        }
        return handled;
    }

    @Override public final boolean isRuneReaderActive() {
        return accessibilityManager != null && accessibilityManager.isEnabled();
    }

    @Override public final boolean clearFocusOnEditorBlur() {
        return false;
    }

    // MARK: - JNI Bridge Callbacks (invoked from CRuneAndroid Semantics.c & AndroidSurfaceHost.c)

    final Class<?> runeHostClass() {
        return RuneSurfaceView.class;
    }

    /** The embedder owns the Activity result launcher. Deliver on the UI thread. */
    public interface DocumentLauncher {
        void launch(long requestID, android.content.Intent intent);
    }

    private final RuneDocumentPicker documents =
        new RuneDocumentPicker(answer -> runeAction("filePick", -1, answer));
    private DocumentLauncher documentLauncher;

    public final void setOnDocumentPick(DocumentLauncher launcher) { documentLauncher = launcher; }

    final float runeDisplayHz() {
        android.view.Display display = getDisplay();
        return display == null ? 0f : display.getRefreshRate();
    }

    // Use the current View and system touch-feedback preference. Do not
    // request VIBRATE permission or override user haptic settings.
    final void performHaptic(int constant) {
        if (!disposed) performHapticFeedback(constant);
    }

    final void startRuneDocumentPick(long id, byte[] options) {
        DocumentLauncher launcher = documentLauncher;
        documents.launch(id, options, launcher == null ? null : launcher::launch);
    }

    /** Forward an Activity launch or new intent to this embedded Rune window. */
    public final boolean handleOpenIntent(android.content.Intent intent, boolean recreated) {
        return RuneIncomingLinks.deliver(this, intent, true, recreated);
    }

    /** Forward a Sharesheet intent when the embedded host owns its Activity. */
    public final boolean handleShareIntent(android.content.Intent intent) {
        return attached && !disposed && RuneIncomingShares.deliver(this, intent, false, false);
    }

    public final void onDocumentPickActivityResult(long id, int code, android.content.Intent data) {
        documents.activityResult(id, code, data);
    }

    public final void deliverDocumentPick(long id, java.util.List<android.net.Uri> uris) {
        documents.deliver(id, uris);
    }

    public final void deliverDocumentPickCancelled(long id) { documents.cancel(id); }

    public final void deliverDocumentPickError(long id, String message) { documents.fail(id, message); }

    final void setRuneHostOptions(int flags) {
        boolean previous = isBackGestureInterceptEnabled();
        hostOptions = flags;
        syncHostOptions();
        if (previous != isBackGestureInterceptEnabled() && backInterceptObserver != null)
            postBackIntercept();
    }

    private final RuneSecureWindow secureWindow = new RuneSecureWindow();
    private boolean secureSurface;
    private boolean surfaceRebuildPending;

    private void syncCapture() {
        boolean enabled = semanticPeer != 0 && !disposed && (hostOptions & 4) != 0;
        Activity activity = findHostingActivity(getContext());
        if (activity == null && getRootView() != null)
            activity = findHostingActivity(getRootView().getContext());
        secureWindow.apply(activity == null ? null : activity.getWindow(), enabled && attached);
        if (secureSurface == enabled) return;
        setSecure(enabled);
        secureSurface = enabled;
        if (!attached || !surfaceReady || disposed || surfaceRebuildPending || getVisibility() != VISIBLE) return;
        // Never reenter surfaceDestroyed/nativeDetach from the draw callback.
        // Recreate the visible surface once on the next UI turn.
        surfaceRebuildPending = true;
        mainHandler.post(() -> {
            surfaceRebuildPending = false;
            if (!attached || disposed || !surfaceReady || getVisibility() != VISIBLE) return;
            boolean hadFocus = hasFocus();
            setVisibility(INVISIBLE);
            setVisibility(VISIBLE);
            if (hadFocus && !hasFocus()) requestFocus();
        });
    }

    private final RunePointerIcon cursor = new RunePointerIcon();

    private void syncHostOptions() {
        cursor.sync(this, semanticPeer == 0 ? 1000 : hostOptions >>> 8);
        syncCapture();
        network.watch(attached && !disposed && semanticPeer != 0 && (hostOptions & 2) != 0);
    }

    /** Embedded hosts keep ownership of the Activity's back dispatcher. */
    public interface BackInterceptObserver { void changed(boolean enabled); }
    private BackInterceptObserver backInterceptObserver;

    public final boolean isBackGestureInterceptEnabled() {
        return !disposed && semanticPeer != 0 && (hostOptions & 1) != 0;
    }
    public final void setBackGestureInterceptObserver(BackInterceptObserver listener) {
        backInterceptObserver = listener;
        if (listener != null) listener.changed(isBackGestureInterceptEnabled());
    }
    private void postBackIntercept() {
        BackInterceptObserver listener = backInterceptObserver;
        post(() -> {
            if (listener != null && backInterceptObserver == listener)
                listener.changed(isBackGestureInterceptEnabled());
        });
    }
    public final boolean backStarted(float touchYPx, int edge) {
        return RunePredictiveBack.sample(this, true, edge, touchYPx, 0);
    }
    public final boolean backProgressed(float progress, float touchYPx, int edge) {
        return RunePredictiveBack.sample(this, false, edge, touchYPx, progress);
    }
    public final boolean backCancelled() { return runeAction("backCancelled", -1, null); }
    public final boolean handleBack() { return runeAction("back", -1, null); }

    final void setRunePeer(long peer) {
        if (semanticPeer == peer) return;
        documents.clear();
        settings.stop();
        network.stop();
        semanticPeer = peer;
        if (peer == 0) { hostOptions = 0; syncCapture(); }
        if (peer != 0) post(() -> {
            if (!disposed && attached && semanticPeer == peer) settings.start();
        });
    }

    final void updateRuneSnapshot(boolean tree, byte[] bytes) {
        if (disposed || nodes == null || field == null) return;
        try {
            JSONObject data = new JSONObject(new String(bytes, StandardCharsets.UTF_8));
            if (tree) nodes.update(data);
            else if (data.has("selection")) selectionUI.update(data.getJSONObject("selection"));
            else field.update(data);
        } catch (JSONException failure) {
            Log.e(TAG, "Invalid semantic snapshot", failure);
        }
    }

    final void requestFrameFromNative() {
        requestFrame();
    }

    final void onRuneCloseRequested() {
        final Runnable listener = onCloseListener;
        if (listener == null) return;
        if (Looper.myLooper() == Looper.getMainLooper()) {
            listener.run();
        } else {
            mainHandler.post(listener);
        }
    }

    final void setSoftKeyboardVisible(boolean show) {
        InputMethodManager manager = ime();
        if (manager == null) return;
        if (show) {
            requestFocus();
            manager.showSoftInput(this, InputMethodManager.SHOW_IMPLICIT);
        } else if (getWindowToken() != null) {
            manager.hideSoftInputFromWindow(getWindowToken(), 0);
        }
    }

    // MARK: - Native Methods

    private native long nativeCreate(
            Context appContext,
            AssetManager assets,
            String factoryName,
            int densityDpi,
            float density,
            boolean dark
    );
    private native void nativeDestroy(long handle);
    private native boolean nativeOnSurfaceCreated(long handle, Surface surface);
    private native void nativeOnSurfaceChanged(long handle, Surface surface, int width, int height, float density, boolean dark);
    private native void nativeOnSurfaceDestroyed(long handle);
    private native double nativeDrawFrame(long handle, int width, int height, float density, boolean dark);
    private native void nativeOnMotion(
            long handle, int action, int pointerId, boolean isMouse,
            int buttons, int meta, float x, float y, float hScroll, float vScroll,
            int flags, int toolType, float pressure, float tilt, float orientation,
            float touchMajor, float touchMinor, long timeMs
    );
    private native boolean nativeOnKey(
            long handle, int action, int keyCode, int meta, int repeatCount, int unicodeChar
    );
    private native void nativeOnFocusChanged(long handle, boolean focused);
    private native void nativeOnVisibilityChanged(long handle, boolean visible);
    private native void nativeOnConfigurationChanged(long handle, int densityDpi, float density, boolean dark);
    private native void nativeOnSafeAreaInsetsChanged(long handle, float top, float right, float bottom, float left);
    private native void nativeOnSuspendInput(long handle);
    private native boolean nativeRuneAction(long peer, String op, int id, byte[] json);
}
