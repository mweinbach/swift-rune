package dev.rune;

import android.graphics.Rect;
import android.os.Build;
import android.text.Editable;
import android.text.InputType;
import android.text.Selection;
import android.text.SpannableStringBuilder;
import android.text.TextUtils;
import android.view.KeyEvent;
import android.view.View;
import android.view.ViewStructure;
import android.view.autofill.AutofillManager;
import android.view.autofill.AutofillValue;
import android.view.inputmethod.BaseInputConnection;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;
import java.util.Objects;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** Android IMEs use document-relative UTF-16 indices. Password editors publish no model text. */
final class RuneField {
    private final RuneHostBridge host;
    private final View view;
    private String key, session, text = "";
    private int anchor, focus, inputType, imeOptions;
    private boolean secure, multiline, app, acceptsContent;
    private String hint;
    private boolean autofillOff;
    private int virtualId, nextVirtualId = 1;
    private final Rect bounds = new Rect();
    private Connection connection;

    RuneField(RuneHostBridge host) {
        this.host = host;
        this.view = host.hostView();
    }
    boolean active() { return key != null; }

    void deactivate() {
        if (Build.VERSION.SDK_INT >= 26) exitAutofill();
        key = session = hint = null;
        text = "";
        if (connection != null) {
            connection.retire();
            connection = null;
        }
        InputMethodManager ime = host.ime();
        if (ime != null && view.getWindowToken() != null) {
            ime.hideSoftInputFromWindow(view.getWindowToken(), 0);
        }
    }

    void update(JSONObject packet) {
        JSONObject next = packet.optJSONObject("mirror");
        String newKey = next == null ? null : next.optString("key");
        String newSession = next == null ? null : next.optString("session");
        boolean newSecure = next != null && next.optBoolean("secure");
        boolean content = next != null && !newSecure && packet.optBoolean("acceptsContent");
        boolean newApp = next != null && next.optBoolean("app");
        boolean newMultiline = packet.optBoolean("multiline");
        int newInput = packet.optInt("inputType", InputType.TYPE_CLASS_TEXT);
        int newOptions = packet.optInt("imeOptions");
        String newHint = packet.optString("autofillHint", null);
        boolean newOff = packet.optBoolean("autofillOff");
        boolean changed = !Objects.equals(key, newKey) || !Objects.equals(session, newSession)
                || secure != newSecure || acceptsContent != content || app != newApp || multiline != newMultiline
                || newInput != inputType || newOptions != imeOptions
                || !Objects.equals(hint, newHint) || autofillOff != newOff
                || packet.optBoolean("restart");
        boolean show = changed || packet.optBoolean("fieldTap");
        key = newKey;
        session = newSession;
        secure = newSecure;
        acceptsContent = content;
        app = newApp;
        multiline = newMultiline;
        inputType = newInput;
        imeOptions = newOptions;
        hint = newHint;
        autofillOff = newOff;
        text = secure || next == null ? "" : next.optString("text");
        anchor = next == null ? 0 : next.optInt("anchor");
        focus = next == null ? 0 : next.optInt("focus");
        JSONArray b = packet.optJSONArray("boundsPx");
        Rect rect = b == null ? new Rect() : new Rect(b.optInt(0), b.optInt(1), b.optInt(2), b.optInt(3));
        boolean moved = !rect.equals(bounds);
        bounds.set(rect);
        if (changed && connection != null) {
            connection.retire();
            connection = null;
        }
        if (Build.VERSION.SDK_INT >= 26 && (show || moved)) syncAutofill(changed);
        InputMethodManager ime = host.ime();
        if (!active()) {
            if (changed) {
                if (ime != null) {
                    if (view.getWindowToken() != null) ime.hideSoftInputFromWindow(view.getWindowToken(), 0);
                    ime.restartInput(view);
                }
                if (host.clearFocusOnEditorBlur()) view.clearFocus();
            }
            return;
        }
        if (show) {
            if (!view.hasFocus()) view.requestFocus();
            if (ime != null) {
                if (changed) ime.restartInput(view);
                if (!ime.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT)) {
                    view.post(() -> {
                        if (!active() || view.getWindowToken() == null || !Objects.equals(session, newSession)
                                || !Objects.equals(key, newKey)) return;
                        if (!view.hasFocus()) view.requestFocus();
                        ime.restartInput(view);
                        ime.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT);
                        if (Build.VERSION.SDK_INT >= 26) notifyAutofill();
                    });
                }
            }
        }
        if (!changed && connection != null) {
            if (connection.model.equals(text) && anchor == connection.modelAnchor
                    && focus == connection.modelFocus && connection.composing()) return;
            connection.reset();
            if (ime != null) ime.updateSelection(view, anchor, focus, -1, -1);
        }
    }

    private Rect localBounds() {
        return bounds.isEmpty() ? new Rect(0, 0, Math.max(1, view.getWidth()), Math.max(1, view.getHeight()))
                                : new Rect(bounds);
    }

    @android.annotation.TargetApi(26)
    private void exitAutofill() {
        int id = virtualId;
        virtualId = 0;
        if (id == 0) return;
        AutofillManager manager = view.getContext().getSystemService(AutofillManager.class);
        if (manager != null) manager.notifyViewExited(view, id);
    }

    @android.annotation.TargetApi(26)
    private void notifyAutofill() {
        if (virtualId == 0 || view.getWindowToken() == null) return;
        AutofillManager manager = view.getContext().getSystemService(AutofillManager.class);
        if (manager == null) return;
        Rect screen = localBounds();
        int[] location = new int[2];
        view.getLocationOnScreen(location);
        screen.offset(location[0], location[1]);
        manager.notifyViewEntered(view, virtualId, screen);
    }

    @android.annotation.TargetApi(26)
    private void syncAutofill(boolean restart) {
        if (!active() || autofillOff || hint == null) {
            exitAutofill();
            view.setImportantForAutofill(active() && autofillOff
                    ? View.IMPORTANT_FOR_AUTOFILL_NO : View.IMPORTANT_FOR_AUTOFILL_AUTO);
            view.setAutofillHints();
            return;
        }
        view.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_YES);
        view.setAutofillHints(hint);
        if (restart || virtualId == 0) {
            exitAutofill();
            virtualId = nextVirtualId;
            nextVirtualId = virtualId == Integer.MAX_VALUE ? 1 : virtualId + 1;
        }
        notifyAutofill();
    }

    @android.annotation.TargetApi(26)
    void provideAutofill(ViewStructure structure) {
        if (!active() || virtualId == 0 || structure.getAutofillId() == null) return;
        structure.setChildCount(1);
        ViewStructure child = structure.newChild(0);
        if (child == null) return;
        child.setAutofillId(structure.getAutofillId(), virtualId);
        child.setAutofillType(View.AUTOFILL_TYPE_TEXT);
        child.setAutofillHints(new String[]{hint});
        child.setInputType(inputType);
        child.setFocused(true);
        child.setFocusable(true);
        child.setEnabled(true);
        child.setVisibility(View.VISIBLE);
        child.setClassName("android.widget.EditText");
        child.setDataIsSensitive(secure || "smsOTPCode".equals(hint));
        if (!secure) child.setAutofillValue(AutofillValue.forText(text));
        Rect box = localBounds();
        child.setDimens(box.left, box.top, 0, 0, Math.max(1, box.width()), Math.max(1, box.height()));
    }

    @android.annotation.TargetApi(26)
    void autofill(android.util.SparseArray<AutofillValue> values) {
        if (virtualId != 0) autofill(values.get(virtualId));
    }

    @android.annotation.TargetApi(26)
    void autofill(AutofillValue value) {
        if (virtualId == 0 || !active() || value == null || !value.isText()
                || TextUtils.isEmpty(value.getTextValue())) return;
        try {
            JSONObject payload = args().put("hint", hint).put("text", value.getTextValue().toString());
            if (!host.runeAction("autofill", -1, payload)) host.runeAction("refresh", -1, null);
        } catch (JSONException ignored) {}
    }

    private JSONObject args() throws JSONException {
        return new JSONObject().put("key", key).put("session", session);
    }

    InputConnection connect(EditorInfo info) {
        if (!active()) return null;
        info.inputType = inputType;
        info.imeOptions |= imeOptions;
        if (secure && (inputType & InputType.TYPE_MASK_CLASS) == InputType.TYPE_CLASS_TEXT) {
            info.inputType |= InputType.TYPE_TEXT_VARIATION_PASSWORD | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS;
        }
        if (secure && Build.VERSION.SDK_INT >= 26) info.imeOptions |= EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING;
        if (Build.VERSION.SDK_INT >= 25)
            info.contentMimeTypes = acceptsContent && !secure ? RuneContent.types() : new String[0];
        info.initialSelStart = anchor; info.initialSelEnd = focus;
        if (Build.VERSION.SDK_INT >= 30 && !secure && !app) info.setInitialSurroundingText(text);
        // Seed auto-capitalization from the model text so the first keystroke after focus gets the
        // right shift state (upstream RuneView.kt `outAttrs.initialCapsMode`).
        int capsOffset = Math.max(0, Math.min(Math.min(anchor, focus), text.length()));
        info.initialCapsMode = secure ? 0 : TextUtils.getCapsMode(text, capsOffset, info.inputType);
        if (connection != null) connection.retire();
        connection = Build.VERSION.SDK_INT >= 34 ? new ModernConnection()
                : Build.VERSION.SDK_INT >= 31 ? new SurroundingConnection()
                : Build.VERSION.SDK_INT >= 25 ? new RichConnection() : new Connection();
        return connection;
    }

    private class Connection extends BaseInputConnection {
        private final SpannableStringBuilder buffer = new SpannableStringBuilder();
        private String model = "";
        // Keep a password IME's uncommitted draft out of getEditable() and
        // every surrounding-text query. Discard it when this connection retires.
        private String secureDraft = "";
        private int modelAnchor, modelFocus;
        private boolean markedModelRegion;
        Connection() { super(view, true); reset(); }
        @Override public Editable getEditable() { return buffer; }
        private final RuneImeWindow.Batch batch = new RuneImeWindow.Batch();
        @Override public boolean beginBatchEdit() { return connection == this && batch.begin(); }
        @Override public boolean endBatchEdit() { return batch.end(); }
        @Override public android.os.Handler getHandler() { return view.getHandler(); }
        @Override public boolean reportFullscreenMode(boolean enabled) { return false; }
        @Override public boolean requestCursorUpdates(int mode) { return false; }
        @Override public boolean clearMetaKeyStates(int states) { return true; }

        final RuneImeWindow query() {
            return RuneImeWindow.read(buffer, Selection.getSelectionStart(buffer), Selection.getSelectionEnd(buffer),
                    connection == this && active() && !secure && !app);
        }
        @Override public CharSequence getTextBeforeCursor(int count, int flags) {
            if (count < 0) return null;
            RuneImeWindow visible = query();
            return visible == null ? "" : visible.before(count);
        }
        @Override public CharSequence getTextAfterCursor(int count, int flags) {
            if (count < 0) return null;
            RuneImeWindow visible = query();
            return visible == null ? "" : visible.after(count);
        }
        @Override public CharSequence getSelectedText(int flags) {
            RuneImeWindow visible = query();
            return visible == null ? null : visible.selected();
        }
        @Override public android.view.inputmethod.ExtractedText getExtractedText(
                android.view.inputmethod.ExtractedTextRequest request, int flags) {
            RuneImeWindow visible = query();
            if (visible == null) return null;
            android.view.inputmethod.ExtractedText out = new android.view.inputmethod.ExtractedText();
            out.text = visible.contents();
            out.startOffset = 0;
            out.partialStartOffset = out.partialEndOffset = -1;
            out.selectionStart = visible.start;
            out.selectionEnd = visible.end;
            return out;
        }
        @Override public int getCursorCapsMode(int modes) {
            RuneImeWindow visible = query();
            return modes == 0 || visible == null ? 0 : TextUtils.getCapsMode(buffer, visible.start, modes);
        }
        @Override public boolean commitCorrection(android.view.inputmethod.CorrectionInfo info) {
            // Correction is advisory. The IME commits the actual replacement separately.
            return connection == this;
        }
        @Override public boolean commitCompletion(android.view.inputmethod.CompletionInfo info) {
            CharSequence label = info == null ? null : info.getText();
            return label != null && commitText(label, 1);
        }
        void retire() {
            batch.reset();
            removeComposingSpans(buffer);
            buffer.clear();
            model = secureDraft = "";
            markedModelRegion = false;
        }
        @Override public void closeConnection() {
            super.closeConnection();
            if (connection == this) connection = null;
            retire();
        }
        void reset() {
            secureDraft = "";
            removeComposingSpans(buffer);
            markedModelRegion = false;
            buffer.replace(0, buffer.length(), text);
            Selection.setSelection(buffer, Math.min(anchor, buffer.length()), Math.min(focus, buffer.length()));
            model = text;
            modelAnchor = anchor;
            modelFocus = focus;
        }
        boolean composing() { return !secureDraft.isEmpty() || getComposingSpanStart(buffer) >= 0; }

        private boolean send(String op, JSONObject payload) {
            if (connection != this || !active()) return false;
            boolean handled = host.runeAction(op, -1, payload);
            if (!handled) host.runeAction("refresh", -1, null);
            return handled;
        }
        private boolean mirror(String op) {
            if (secure || app || connection != this) return false;
            try {
                JSONObject payload = args().put("base", 0).put("expected", model)
                    .put("anchor", Selection.getSelectionStart(buffer)).put("focus", Selection.getSelectionEnd(buffer));
                if (op.equals("edit")) payload.put("text", buffer.toString());
                if (!send(op, payload)) return false;
                if (op.equals("edit")) model = buffer.toString();
                modelAnchor = Selection.getSelectionStart(buffer);
                modelFocus = Selection.getSelectionEnd(buffer);
                return true;
            } catch (JSONException error) { return false; }
        }
        private boolean selectModel(int start, int end) {
            try {
                if (!send("selection", args().put("base", 0).put("expected", model)
                        .put("anchor", start).put("focus", end))) return false;
                modelAnchor = start;
                modelFocus = end;
                return true;
            }
            catch (JSONException error) { return false; }
        }
        private boolean preedit() {
            int lo = getComposingSpanStart(buffer), hi = getComposingSpanEnd(buffer);
            String marked = lo < 0 || hi < lo ? "" : buffer.subSequence(lo, hi).toString();
            try { return send("preedit", args().put("text", marked)
                        .put("focus", Math.max(0, Math.min(marked.length(), Selection.getSelectionEnd(buffer) - Math.max(lo, 0))))); }
            catch (JSONException error) { return false; }
        }
        @Override public boolean setComposingText(CharSequence value, int cursor) {
            if (value == null) value = "";
            if (connection != this) return false;
            if (secure) {
                secureDraft = value.toString();
                return true;
            }
            if (markedModelRegion && !selectModel(getComposingSpanStart(buffer), getComposingSpanEnd(buffer))) return false;
            markedModelRegion = false;
            if (!super.setComposingText(value, cursor)) return false;
            return preedit();
        }
        @Override public boolean setComposingRegion(int start, int end) {
            if (connection != this || secure || app) return false;
            if (composing() && !markedModelRegion && !finishComposingText()) return false;
            if (!super.setComposingRegion(start, end)) return false;
            // An IME can mark existing text without moving the insertion caret.
            markedModelRegion = composing();
            return true;
        }
        private boolean secureCommit(String inserted) {
            secureDraft = "";
            try { return inserted.isEmpty() || send("secureInsert", args().put("text", inserted)); }
            catch (JSONException error) { return false; }
        }
        private boolean appCommit(String inserted) {
            removeComposingSpans(buffer);
            buffer.clear();
            Selection.setSelection(buffer, 0);
            try { return send(inserted.isEmpty() ? "preedit" : "appCommit", args().put("text", inserted)); }
            catch (JSONException error) { return false; }
        }
        @Override public boolean finishComposingText() {
            if (connection != this) return false;
            if (!composing()) return true;
            if (secure) return secureCommit(secureDraft);
            if (app) return appCommit(buffer.toString());
            super.finishComposingText();
            markedModelRegion = false;
            return mirror("edit");
        }
        @Override public boolean commitText(CharSequence value, int cursor) {
            if (value == null) value = "";
            if (connection != this) return false;
            if (secure) return secureCommit(value.toString());
            if (app) return appCommit(value.toString());
            markedModelRegion = false;
            return super.commitText(value, cursor) && mirror("edit");
        }
        @Override public boolean setSelection(int start, int end) {
            if (connection != this || !super.setSelection(start, end)) return false;
            if (secure || (app && !composing())) return true;
            return composing() && !markedModelRegion ? preedit() : mirror("selection");
        }
        @Override public boolean deleteSurroundingText(int before, int after) { return delete(before, after, false); }
        @Override public boolean deleteSurroundingTextInCodePoints(int before, int after) { return delete(before, after, true); }
        private boolean delete(int before, int after, boolean points) {
            if (connection != this || before < 0 || after < 0) return false;
            if (!secure && (!app || composing())) {
                boolean ok = points ? super.deleteSurroundingTextInCodePoints(before, after) : super.deleteSurroundingText(before, after);
                return ok && (composing() && !markedModelRegion ? preedit() : mirror("edit"));
            }
            if (secure && !secureDraft.isEmpty()) {
                int end = secureDraft.length();
                int cut = points ? secureDraft.offsetByCodePoints(end, -Math.min(before, secureDraft.codePointCount(0, end)))
                                 : Math.max(0, end - before);
                if (cut > 0 && cut < end && Character.isLowSurrogate(secureDraft.charAt(cut))) cut--;
                secureDraft = secureDraft.substring(0, cut);
                return true;
            }
            try {
                return send(secure ? "secureDelete" : "appDelete",
                        args().put("before", before).put("after", after).put("points", points));
            } catch (JSONException error) { return false; }
        }
        @Override public boolean performEditorAction(int action) {
            if (composing() && !finishComposingText()) return false;
            try { return send("return", args()); } catch (JSONException error) { return false; }
        }
        @Override public boolean sendKeyEvent(KeyEvent keyEvent) {
            // Hardware keyboard and editor-synthesized key events use NativeActivity's normal input queue.
            if (connection != this) return false;
            super.sendKeyEvent(keyEvent);
            return true;
        }
    }

    @android.annotation.TargetApi(25)
    private class RichConnection extends Connection {
        private boolean accepts() {
            return connection == this && acceptsContent && !secure && active() && view.isAttachedToWindow();
        }

        @Override public boolean commitContent(android.view.inputmethod.InputContentInfo content, int flags,
                                               android.os.Bundle opts) {
            if (!accepts() || content == null) return false;
            boolean granted = false;
            try {
                if ((flags & InputConnection.INPUT_CONTENT_GRANT_READ_URI_PERMISSION) != 0) {
                    content.requestPermission();
                    granted = true;
                }
                android.net.Uri uri = content.getContentUri();
                if (uri == null || !"content".equals(uri.getScheme())) return false;
                android.content.ContentResolver resolver = view.getContext().getContentResolver();
                android.content.ClipDescription description = content.getDescription();
                int type = -1;
                if (description != null) {
                    for (int i = 0; i < description.getMimeTypeCount() && type < 0; ++i)
                        type = RuneContent.index(description.getMimeType(i));
                }
                if (type < 0) type = RuneContent.index(resolver.getType(uri));
                if (type < 0) return false;
                byte[] link = RuneContent.encodeLink(content.getLinkUri() == null ? null : content.getLinkUri().toString());
                byte[] payload;
                try (java.io.InputStream stream = resolver.openInputStream(uri)) {
                    payload = RuneContent.read(stream, link, RuneContent.LIMIT);
                }
                // Opening the provider can change focus or invalidate the old editor.
                return payload != null && accepts() && host.runePayload("imeContent", (type << 16) | link.length, payload);
            } catch (java.io.IOException | RuntimeException denied) {
                return false;
            } finally {
                if (granted) {
                    try { content.releasePermission(); } catch (RuntimeException ignored) {}
                }
            }
        }
    }

    @android.annotation.TargetApi(31)
    private class SurroundingConnection extends RichConnection {
        @Override public android.view.inputmethod.SurroundingText getSurroundingText(
                int before, int after, int flags) {
            if (before < 0 || after < 0) return null;
            RuneImeWindow visible = query();
            if (visible == null) return null;
            String left = visible.before(before);
            String selected = visible.selected();
            if (selected == null) selected = "";
            return new android.view.inputmethod.SurroundingText(left + selected + visible.after(after),
                    left.length(), left.length() + selected.length(), visible.start - left.length());
        }
    }

    @android.annotation.TargetApi(34)
    private final class ModernConnection extends SurroundingConnection {
        @Override public boolean replaceText(int start, int end, CharSequence value, int cursor,
                                             android.view.inputmethod.TextAttribute attribute) {
            if (connection != this || start < 0 || end < 0) return false;
            if (secure) return start == 0 && end == 0 && commitText(value, cursor);
            return finishComposingText() && setSelection(start, end) && commitText(value, cursor);
        }
    }
}
