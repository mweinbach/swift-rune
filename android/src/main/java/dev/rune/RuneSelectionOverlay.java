package dev.rune;

import android.content.Context;
import android.content.res.TypedArray;
import android.graphics.Canvas;
import android.graphics.Rect;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.view.ActionMode;
import android.view.Gravity;
import android.view.Menu;
import android.view.MenuItem;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.ViewTreeObserver;
import android.widget.Magnifier;
import android.widget.PopupWindow;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** Native selection UI shared by RuneActivity and an embedded RuneSurfaceView.
 * The runtime owns the selection and editor. These controls receive only
 * handle geometry in view pixels and a bitset of permitted menu commands. */
final class RuneSelectionOverlay implements ViewTreeObserver.OnScrollChangedListener {
    private static final int START = 0, END = 1, CARET = 2;
    private static final int[] IDS = { android.R.id.cut, android.R.id.copy,
            android.R.id.paste, android.R.id.selectAll };
    private static final int[] LABELS = { android.R.string.cut, android.R.string.copy,
            android.R.string.paste, android.R.string.selectAll };
    private final RuneHostBridge bridge;
    private final View host;
    private final Handle start, end, caret;
    private final Rect rect = new Rect();
    private ActionMode mode;
    private static final int LEARN_ID = 0x5255_0001, SUGGESTION_ID = 0x5255_0100;
    private static final int SUGGESTION_CODE = 100, SUGGESTION_COUNT = 5;
    private int actions;
    private String[] suggestions = new String[SUGGESTION_COUNT];
    private String learnLabel = "";
    private Object magnifier;
    private ViewTreeObserver observer;

    RuneSelectionOverlay(RuneHostBridge bridge) {
        this.bridge = bridge;
        host = bridge.hostView();
        start = new Handle(START, android.R.attr.textSelectHandleLeft, .75f);
        end = new Handle(END, android.R.attr.textSelectHandleRight, .25f);
        caret = new Handle(CARET, android.R.attr.textSelectHandle, .5f);
    }

    void update(JSONObject packet) throws JSONException {
        if (!host.isAttachedToWindow() || host.getWindowToken() == null || !host.isShown()) {
            dismiss();
            return;
        }
        start.set(packet.optJSONArray("start"));
        end.set(packet.optJSONArray("end"));
        caret.set(packet.optJSONArray("caret"));
        showMagnifier(packet.optJSONArray("magnifier"));
        showMenu(packet);
        // An embedded view can move in a native scroll container without a
        // frame or a layout change in the Rune guest.
        if (start.shown() || end.shown() || caret.shown()) {
            if (observer == null || !observer.isAlive()) {
                observer = host.getViewTreeObserver();
                observer.addOnScrollChangedListener(this);
            }
        } else {
            stopObserving();
        }
    }

    @Override public void onScrollChanged() {
        start.position();
        end.position();
        caret.position();
        if (mode != null) mode.invalidateContentRect();
    }

    private void stopObserving() {
        if (observer != null && observer.isAlive()) observer.removeOnScrollChangedListener(this);
        observer = null;
    }

    void dismiss() {
        stopObserving();
        start.dismiss();
        end.dismiss();
        caret.dismiss();
        showMagnifier(null);
        finishMenu();
    }

    private void fill(Menu menu) {
        menu.clear();
        int order = 0;
        for (int slot = 0; slot < suggestions.length; ++slot) {
            if (suggestions[slot] == null) continue;
            menu.add(Menu.NONE, SUGGESTION_ID + slot, order++, suggestions[slot])
                    .setShowAsAction(MenuItem.SHOW_AS_ACTION_IF_ROOM);
        }
        for (int n = 0; n < IDS.length; ++n) {
            if ((actions & (1 << n)) != 0) {
                menu.add(Menu.NONE, IDS[n], order++, LABELS[n]).setShowAsAction(MenuItem.SHOW_AS_ACTION_IF_ROOM);
            }
        }
        if ((actions & 16) != 0) {
            String title = learnLabel.isEmpty() ? "Add to dictionary" : learnLabel;
            menu.add(Menu.NONE, LEARN_ID, order, title).setShowAsAction(MenuItem.SHOW_AS_ACTION_NEVER);
        }
    }

    private final ActionMode.Callback2 toolbar = new ActionMode.Callback2() {
        @Override public boolean onCreateActionMode(ActionMode m, Menu menu) {
            fill(menu);
            return menu.size() != 0;
        }
        @Override public boolean onPrepareActionMode(ActionMode m, Menu menu) {
            fill(menu);
            return true;
        }
        @Override public boolean onActionItemClicked(ActionMode m, MenuItem item) {
            if (mode != m) return false;
            int slot = item.getItemId() - SUGGESTION_ID;
            if (slot >= 0 && slot < suggestions.length && suggestions[slot] != null &&
                    suggestions[slot].contentEquals(item.getTitle())) {
                return bridge.runeAction("textToolbar", SUGGESTION_CODE + slot, null);
            }
            if (item.getItemId() == LEARN_ID && (actions & 16) != 0) {
                return bridge.runeAction("textToolbar", 5, null);
            }
            for (int n = 0; n < IDS.length; ++n) {
                if (item.getItemId() == IDS[n] && (actions & (1 << n)) != 0) {
                    return bridge.runeAction("textToolbar", n + 1, null);
                }
            }
            return false;
        }
        @Override public void onGetContentRect(ActionMode m, View view, Rect out) { out.set(rect); }
        @Override public void onDestroyActionMode(ActionMode m) {
            if (mode != m) return; // programmatic finish, including stale callbacks
            mode = null;
            clearActions();
            bridge.runeAction("textToolbar", 0, null);
        }
    };

    private void clearActions() {
        actions = 0;
        java.util.Arrays.fill(suggestions, null);
        learnLabel = "";
    }

    private void showMenu(JSONObject packet) throws JSONException {
        int mask = packet.getInt("actions") & 31;
        JSONArray bounds = packet.getJSONArray("rect");
        JSONArray labels = packet.optJSONArray("suggestions");
        JSONArray codes = packet.optJSONArray("suggestionCodes");
        String learn = packet.optString("learnLabel", "");
        String[] titles = new String[SUGGESTION_COUNT];
        boolean hasSuggestion = false;
        for (int n = 0; labels != null && n < Math.min(labels.length(), titles.length); ++n) {
            int slot = codes == null ? n : codes.optInt(n, -1) - SUGGESTION_CODE;
            String replacement = labels.optString(n, "");
            if (slot < 0 || slot >= titles.length || replacement.isEmpty()) continue;
            titles[slot] = replacement;
            hasSuggestion = true;
        }
        if (mask == 0 && !hasSuggestion) {
            finishMenu();
            return;
        }
        int x = coordinate(bounds, 0), y = coordinate(bounds, 1);
        int right = Math.max(x + 1, coordinate(bounds, 2));
        int bottom = Math.max(y + 1, coordinate(bounds, 3));
        boolean moved = rect.left != x || rect.top != y || rect.right != right || rect.bottom != bottom;
        boolean changed = mask != actions || !java.util.Arrays.equals(suggestions, titles)
                || !learnLabel.equals(learn);
        suggestions = titles;
        learnLabel = learn;
        actions = mask;
        rect.set(x, y, right, bottom);
        if (mode == null) {
            try { mode = host.startActionMode(toolbar, ActionMode.TYPE_FLOATING); }
            catch (RuntimeException ignored) { /* window destroyed during dispatch */ }
        } else {
            if (changed) mode.invalidate();
            if (moved && mode != null) mode.invalidateContentRect();
        }
    }

    private void finishMenu() {
        clearActions();
        ActionMode old = mode;
        mode = null;
        if (old != null) {
            try { old.finish(); } catch (RuntimeException ignored) { /* window already detached */ }
        }
    }

    private static int coordinate(JSONArray v, int n) throws JSONException {
        return Math.round((float) v.getDouble(n));
    }

    @SuppressWarnings("deprecation")
    private void showMagnifier(JSONArray point) {
        if (Build.VERSION.SDK_INT < 28) return;
        try {
            if (point == null) {
                if (magnifier != null) ((Magnifier) magnifier).dismiss();
                magnifier = null;
            } else {
                if (magnifier == null) {
                    magnifier = Build.VERSION.SDK_INT >= 29
                            ? new Magnifier.Builder(host).build() : new Magnifier(host);
                }
                ((Magnifier) magnifier).show((float) point.optDouble(0), (float) point.optDouble(1));
            }
        } catch (RuntimeException ignored) {
            // A SurfaceView may be between two buffers during a resize.
        }
    }

    private int dp(float units) {
        return Math.max(1, Math.round(units * host.getResources().getDisplayMetrics().density));
    }

    private Drawable handleDrawable(int attribute) {
        Context context = host.getContext();
        TypedArray style = context.obtainStyledAttributes(new int[]{attribute, android.R.attr.colorAccent});
        try {
            Drawable themed = style.getDrawable(0);
            if (themed != null) return themed.mutate();
            GradientDrawable fallback = new GradientDrawable();
            fallback.setShape(GradientDrawable.OVAL);
            fallback.setColor(style.getColor(1, 0xff1a73e8));
            fallback.setSize(dp(22), dp(22));
            return fallback;
        } finally {
            style.recycle();
        }
    }

    private final class Handle {
        private final int kind, attribute;
        private final float hotspot;
        private final int[] location = new int[2];
        private PopupWindow popup;
        private float x, top, bottom, downX, downY, dx, dy;
        private boolean dragging;

        Handle(int kind, int attribute, float hotspot) {
            this.kind = kind;
            this.attribute = attribute;
            this.hotspot = hotspot;
        }

        private PopupWindow create() {
            final Drawable icon = handleDrawable(attribute);
            View target = new View(host.getContext()) {
                @Override protected void onDraw(Canvas canvas) {
                    int w = icon.getIntrinsicWidth() > 0 ? icon.getIntrinsicWidth() : dp(22);
                    int h = icon.getIntrinsicHeight() > 0 ? icon.getIntrinsicHeight() : dp(22);
                    int left = Math.max(0, Math.round((getWidth() - w) * hotspot));
                    icon.setBounds(left, 0, left + w, h);
                    icon.draw(canvas);
                }
            };
            target.setOnTouchListener((view, event) -> touch(event));
            PopupWindow window = new PopupWindow(target, dp(48), dp(48), false);
            window.setTouchable(true);
            window.setClippingEnabled(false);
            window.setBackgroundDrawable(null);
            return window;
        }

        boolean shown() { return popup != null && popup.isShowing(); }

        void set(JSONArray anchor) throws JSONException {
            if (anchor == null) {
                dismiss();
                return;
            }
            x = (float) anchor.getDouble(0);
            top = (float) anchor.getDouble(1);
            bottom = (float) anchor.getDouble(2);
            if (popup == null) popup = create();
            position();
        }

        void position() {
            if (popup == null) return;
            int size = dp(48);
            host.getLocationInWindow(location);
            int left = location[0] + Math.round(x - size * hotspot);
            int y = location[1] + Math.round(bottom);
            try {
                if (shown()) {
                    popup.update(left, y, size, size);
                } else {
                    popup.showAtLocation(host, Gravity.NO_GRAVITY, left, y);
                }
            } catch (RuntimeException ignored) { /* host lost its window token */ }
        }

        void dismiss() {
            dragging = false;
            if (shown()) {
                try { popup.dismiss(); } catch (RuntimeException ignored) { /* host destroyed */ }
            }
            popup = null;
        }

        private void send(String op, float x, float y) {
            try { bridge.runeAction(op, kind, new JSONObject().put("x", x).put("y", y)); }
            catch (JSONException ignored) { /* ignore non-finite motion coordinates */ }
        }

        private boolean touch(MotionEvent event) {
            host.getLocationOnScreen(location);
            float localX = event.getRawX() - location[0], localY = event.getRawY() - location[1];
            float mid = (top + bottom) * .5f;
            switch (event.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    downX = event.getRawX();
                    downY = event.getRawY();
                    dx = localX - x;
                    dy = localY - mid;
                    dragging = kind != CARET;
                    if (dragging) send("handleGrab", x, mid);
                    return true;
                case MotionEvent.ACTION_MOVE:
                    if (!dragging && kind == CARET) {
                        int slop = ViewConfiguration.get(host.getContext()).getScaledTouchSlop();
                        if (Math.hypot(event.getRawX() - downX, event.getRawY() - downY) < slop) return true;
                        dragging = true;
                        send("handleGrab", x, mid);
                    }
                    if (dragging) send("handleMove", localX - dx, localY - dy);
                    return true;
                case MotionEvent.ACTION_UP:
                case MotionEvent.ACTION_CANCEL:
                    if (dragging) {
                        dragging = false;
                        bridge.runeAction("handleRelease", kind, null);
                    } else if (kind == CARET && event.getActionMasked() == MotionEvent.ACTION_UP) {
                        bridge.runeAction("caretTap", kind, null);
                    }
                    return true;
                default: return false;
            }
        }
    }
}
