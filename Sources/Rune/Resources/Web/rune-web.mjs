import {mountNativeViews} from './rune-native-view.mjs';
import {preferredHourCycle} from './rune-web-intl.mjs';
import {mountWindowKeyboard} from './rune-web-keyboard.mjs';
import {finishGPUFrame, HandoverTimeout, readHandoverDrift} from './rune-web-handover.mjs';
import {mountRuneCaptures} from './rune-web-capture.mjs';
import { mountTouchHandles } from './rune-web-touch-handles.mjs';
import { forwardCanvasPointer, mountWebKitGestures, packPointerTelemetry, pointerSamples, rememberWheelSource, wheelMetadata } from './rune-web-pointer.mjs';
import { fieldReplacement, mountAppIme } from './rune-web-ime.mjs';
import { mountFullScreen } from './rune-web-fullscreen.mjs';
import { presentWebShare } from './rune-web-share.mjs';
import { drainExternalLinks } from './rune-web-links.mjs';
import { guardRuneExports, dispatchPanic, registerRunePanicCleanup } from './rune-web-panic.mjs';
import { mountRuneNavigation } from './rune-web-navigation.mjs';
import { activeElementIn, mountHostFocus } from './rune-web-focus.mjs';
import { mountClickThrough } from './rune-web-click-through.mjs';
import { mountRuneIslands } from './rune-web-islands.mjs';
import { clockChange, mountRuneCanvasCoverage, mountRuneFrameClock, sampleWallClock } from './rune-web-wake.mjs';
import { selectRuneCanvas } from './rune-web-page.mjs';
import { runePageNow } from './rune-page-clock.mjs';
import { makeCPUFrameTransfer, mountCPUUnderlay, waitForQuiet, startCPUFirstGPU } from './rune-web-cpu-start.mjs';
import { canvasHiddenOrDetached, dispatchGpuFallback, isFullWindow, isSoftwareRenderer,
    recoveryDelay, restoreGPU, showGPUError, SurfaceAcquisitionError, SurfaceConfigurationError, webStart } from './rune-webgpu-health.mjs';
import { mountRuneSpelling } from './rune-web-spell.mjs';
import { mountRuneCredentials } from './rune-web-credentials.mjs';
import { mountRuneAutoscroll, navigatorPlatformHint } from './rune-web-autoscroll.mjs';
export { navigatorPlatformHint };
import { mountRunePopup } from './rune-web-popup.mjs';
import { mountRuneCursor } from './rune-web-cursor.mjs';
import { allocateWebFileID, mountRuneClipboard } from './rune-clipboard.mjs';
import { createRuneFileTransport } from './rune-web-files.mjs';
import { accessibilitySchedule, mountRuneAccessibility } from './rune-web-accessibility.mjs';
import { disposeRuneHighlights } from './rune-web-highlights.mjs';
import { disposeRuneMermaid } from './rune-web-mermaid.mjs';
import { disposeRuneNotifications } from './rune-web-notifications.mjs';
import { mountRuneTextFonts, runeTextFontsReady, withRuneTextSceneBatch } from './rune-web-text.mjs';
import { createRuneLottieLoader } from './rune-web-lottie.mjs';
import { createRuneMathLoader } from './rune-web-math.mjs';
import { createRuneWasmWorkers } from './rune-web-wasm-worker.mjs';
import { createRuneVideoHost } from './rune-web-video.mjs';
import { createRuneRecorderHost } from './rune-web-recorder.mjs';
import { disposeRuneSpeech } from './rune-web-speech.mjs';
import { createRuneSurfaceHost } from './rune-web-surfaces.mjs';
import { createRuneImageDecoder } from './rune-web-images.mjs';
import { formatFsaTypes, formatPickerAccept, pickerAriaLabel, pickerRequests } from './rune-web-file-picker.mjs';
import { FIELD_CONTROL_KEYS, isPasteChord, webModifierState } from './rune-web-keys.mjs';
import { mountRuneDevState } from './rune-web-dev-state.mjs';
import { createRuneWakeLock } from './rune-web-wake-lock.mjs';
import { printRuneJob } from './rune-web-print.mjs';
export { createRuneTextImports, instantiateRuneBrowser } from './rune-web-text.mjs';
export { claimWebFile, webFile, releaseWebFile, readWebFile } from './rune-clipboard.mjs';

// Match RuneEdit's platform selection on Safari and Chromium iOS devices.
export function isMac(nav = globalThis.navigator) {
    const modern = typeof nav?.userAgentData?.platform === 'string' ? nav.userAgentData.platform.trim() : '';
    const fallback = typeof nav?.platform === 'string' ? nav.platform.trim() : '';
    return /^(?:mac|iphone|ipad|ipod|ios)/i.test(modern && modern.toLowerCase() !== 'unknown' ? modern : fallback);
}
const IS_MAC = isMac();
const IS_FIREFOX = typeof navigator !== 'undefined' && /Firefox\//.test(navigator.userAgent || '');
const FUNCTION_KEY = /^F([1-9]|1\d|2[0-4])$/;
const MEDIA_KEYS = ['MediaPlayPause', 'MediaPlay', 'MediaPause', 'MediaTrackNext', 'MediaTrackPrevious', 'MediaStop', 'MediaFastForward', 'MediaRewind'];
const BROWSER_NAV_KEYS = ['BrowserBack', 'BrowserForward'];
const NO_AUTOCORRECT_MODES = new Set(['email', 'url', 'numeric', 'decimal', 'tel', 'none']);
const NO_AUTOCORRECT_AUTOFILL = new Set(['username', 'email', 'one-time-code', 'url', 'tel']);
const WORDS_AUTOCAP_AUTOFILL = new Set(['name', 'given-name', 'family-name', 'organization']);
const RECONCILE_BACKOFF_MS = [40, 120, 400, 1200, 1200];

const graphemeSegmenter = typeof Intl?.Segmenter === 'function'
    ? new Intl.Segmenter(undefined, { granularity: 'grapheme' })
    : null;

const coarsePointer = () => typeof matchMedia === 'function' && matchMedia('(pointer: coarse)').matches;

function appWindow() {
    return globalThis.navigator?.standalone === true
        || (typeof matchMedia === 'function'
            && matchMedia('(display-mode: standalone), (display-mode: window-controls-overlay), (display-mode: minimal-ui)').matches);
}

// Detects platforms whose browser dispatches touch `contextmenu` while the finger is still down
// (Android, ChromeOS, Linux), excluding Windows, iOS/iPadOS, and macOS (#1827).
export function supportsLiveTouchContextMenu(nav = globalThis.navigator) {
    if (!nav) return false;
    const uad = (nav.userAgentData?.platform ?? '').toLowerCase();
    const plat = (nav.platform ?? '').toLowerCase();
    const ua = (nav.userAgent ?? '').toLowerCase();
    const maxTouch = typeof nav.maxTouchPoints === 'number' ? nav.maxTouchPoints : 0;
    if (uad.includes('win') || uad.includes('mac') || uad.includes('ios')) return false;
    if (plat.includes('win') || plat.includes('mac') || /iphone|ipad|ipod/.test(plat)) return false;
    if (/windows|iphone|ipad|ipod|macintosh|mac os x/.test(ua)) return false;
    if (plat === 'macintel' && maxTouch > 1) return false;
    if (uad.includes('android') || uad.includes('chrome os') || uad.includes('chromeos') || uad.includes('linux')) return true;
    if (plat.includes('linux') || plat.includes('android')) return true;
    return /android|cros|linux/.test(ua);
}

// Browser preferred languages as BCP 47 tags, most preferred first (#2053).
export function preferredLanguages(nav = globalThis.navigator) {
    if (!nav) return [];
    const raw = nav.languages?.length ? [...nav.languages] : (nav.language ? [nav.language] : []);
    return raw.filter(tag => typeof tag === 'string' && tag.trim().length > 0);
}

function browserShortcut(event, inField = false) {
    const chord = (event.metaKey || event.ctrlKey) && !event.getModifierState?.('AltGraph');
    if (event.key === 'F5' || event.key === 'F12' || BROWSER_NAV_KEYS.includes(event.key)) return true;
    if (!chord) return false;
    const k = String(event.key ?? '').toLowerCase();
    if (event.altKey) {
        if (['i', 'j', 'u'].includes(k)) return true;
        if (IS_MAC) {
            if (k === 'c') return true;
            if (!/^[a-z]$/i.test(event.key) && ['KeyI', 'KeyJ', 'KeyU', 'KeyC'].includes(event.code)) return true;
        }
        return false;
    }
    if (event.shiftKey && (k === 'c' || (!IS_MAC && ['i', 'j'].includes(k)))) return true;
    if (['t', 'w', 'n'].includes(k) && appWindow()) return false;
    if (k === 'c') return !inField;
    return ['r', 'l', 't', 'w', 'n', 'f', 'g', '=', '+', '-', '0'].includes(k);
}

function normalizeTextarea(raw) {
    if (!raw || !raw.includes('\r')) return { dom: raw ?? '', crlfs: null };
    const crlfs = [];
    const dom = raw.replace(/\r\n?/g, (match, offset) => {
        if (match.length === 2) crlfs.push(offset);
        return '\n';
    });
    return { dom, crlfs: crlfs.length ? crlfs : null };
}

function rawToDom(offset, crlfs) {
    if (!crlfs) return offset;
    let lo = 0, hi = crlfs.length;
    while (lo < hi) {
        const mid = (lo + hi) >> 1;
        if (crlfs[mid] < offset) lo = mid + 1;
        else hi = mid;
    }
    return offset - lo;
}

function domToRaw(offset, crlfs) {
    if (!crlfs) return offset;
    let lo = 0, hi = crlfs.length;
    while (lo < hi) {
        const mid = (lo + hi) >> 1;
        if (crlfs[mid] - mid < offset) lo = mid + 1;
        else hi = mid;
    }
    return offset + lo;
}

function isAutofilled(input) {
    if (typeof input?.matches !== 'function') return false;
    for (const selector of [':autofill', ':-webkit-autofill']) {
        try { if (input.matches(selector)) return true; } catch {}
    }
    return false;
}

function moreThanOneGrapheme(text, segmenter = graphemeSegmenter) {
    if (!segmenter || !text) return false;
    let count = 0;
    for (const _ of segmenter.segment(text)) {
        if (++count > 1) return true;
    }
    return false;
}

function secureKind(event, input) {
    if (isAutofilled(input)) return 'secure_replace';
    const type = event?.inputType;
    if (!type || type === 'insertReplacementText') return 'secure_replace';
    if (type === 'insertText') {
        const added = event.data ?? input?.value ?? '';
        if (moreThanOneGrapheme(added)) return 'secure_replace';
    }
    return 'secure';
}

function applyEnterKeyHint(field, mode, secure, hint) {
    const action = hint || (!secure && mode === 'search' ? 'search' : '');
    if (action) field.setAttribute('enterkeyhint', action);
    else field.removeAttribute('enterkeyhint');
}

function applyInputSemantics(field, inputMode, autofill, secure, enterKeyHint) {
    const mode = inputMode || 'text';
    const af = autofill || '';
    field.inputMode = mode;
    if (secure) {
        const nextAf = af || 'current-password';
        field.autocomplete = nextAf;
        field.setAttribute('autocomplete', nextAf);
        field.name = af === 'new-password' ? 'new-password' : 'password';
        field.setAttribute('autocorrect', 'off');
        field.setAttribute('autocapitalize', 'off');
        field.spellcheck = false;
        applyEnterKeyHint(field, mode, true, enterKeyHint);
        return;
    }
    if (field.tagName === 'INPUT') {
        // type=email and type=number have no setSelectionRange. Keep focused
        // editors selection-safe and express those keyboards via inputMode.
        const type = mode === 'search' ? 'search'
            : (mode === 'url' || af === 'url') ? 'url'
            : (mode === 'tel' || af === 'tel') ? 'tel' : 'text';
        if (field.type !== type) field.type = type;
        const name = af && af !== 'off' ? af : (mode !== 'text' && mode !== 'none' ? mode : '');
        if (name) field.setAttribute('name', name);
        else field.removeAttribute('name');
    }
    const noCorrect = NO_AUTOCORRECT_MODES.has(mode) || NO_AUTOCORRECT_AUTOFILL.has(af);
    const autoCap = noCorrect || mode === 'search' ? 'none'
        : WORDS_AUTOCAP_AUTOFILL.has(af) ? 'words' : 'sentences';
    field.setAttribute('autocapitalize', autoCap);
    field.setAttribute('autocorrect', noCorrect ? 'off' : 'on');
    field.spellcheck = !noCorrect;
    applyEnterKeyHint(field, mode, false, enterKeyHint);
    if (af) {
        field.autocomplete = af;
        field.setAttribute('autocomplete', af);
    } else {
        field.autocomplete = '';
        field.removeAttribute('autocomplete');
    }
}

function keyEvent(event) {
    // Lock keys, AltGraph and Hyper ride along so the host's key modifier state tracks them (39ebfbf6f, bcd0aec10).
    return { kind: 'key', code: event.code, key: event.key, repeated: event.repeat, shift: event.shiftKey,
        ctrl: event.ctrlKey, alt: event.altKey, cmd: event.metaKey, ...webModifierState(event), isMac: IS_MAC };
}

// Browser file handles opened through optional web file dialog bridge (#2635).
const pickedFiles = new Map();

function offerPickedFiles(entries) {
    const out = [];
    for (const entry of entries) {
        const id = allocateWebFileID();
        pickedFiles.set(id, Object.assign({ claimed: false }, entry));
        out.push({ id, name: entry.name ?? '', type: entry.file?.type ?? '', size: entry.file?.size ?? 0 });
    }
    return out;
}

function settlePickedFiles(offered) {
    for (const { id } of offered ?? []) {
        if (pickedFiles.get(id)?.claimed === false) pickedFiles.delete(id);
    }
}

export function claimPickedFile(id) {
    const entry = pickedFiles.get(id);
    if (!entry || entry.claimed) return false;
    entry.claimed = true;
    return true;
}

export function pickedFile(id) { return pickedFiles.get(id)?.file ?? pickedFiles.get(id)?.handle; }

export function releasePickedFile(id) { pickedFiles.delete(id); }

export async function readPickedFile(id, maxBytes = 256 * 1024 * 1024) {
    const entry = pickedFiles.get(id);
    if (!entry) return undefined;
    const file = entry.kind === 'save-fsa' ? await entry.handle.getFile() : entry.file;
    if (!file) throw new Error('this browser file handle is write-only');
    if (file.size > maxBytes || maxBytes < 0) return undefined;
    const bytes = new Uint8Array(await file.arrayBuffer());
    return bytes.byteLength <= maxBytes ? bytes : undefined;
}

export async function writePickedFile(id, bytes) {
    const entry = pickedFiles.get(id);
    if (!entry) throw new Error('browser file handle is no longer available');
    if (entry.kind === 'save-fsa' && entry.handle) {
        const writable = await entry.handle.createWritable();
        try {
            await writable.write(bytes);
            await writable.close();
        } catch (err) {
            try { await writable.abort?.(); } catch {}
            throw err;
        }
        return;
    }
    if (entry.kind === 'save-download') {
        const blob = new Blob([bytes]);
        const url = URL.createObjectURL(blob);
        const a = document.createElement('a');
        a.href = url;
        a.download = entry.name || 'download';
        a.style.cssText = 'position:fixed;left:-9999px;top:-9999px;opacity:0;';
        document.body?.append?.(a);
        try { a.click(); } finally { a.remove?.(); }
        setTimeout(() => URL.revokeObjectURL(url), 1000);
        return;
    }
    throw new Error('browser <input type="file"> handles are read-only');
}

// Mount alongside Rune's canvas. The page keeps its native text field for screen
// readers, IMEs and text editing, while Rune owns the model and draws its contents.
export function mountRuneFields(canvas, send, placeEditor, { isPopupOpen, isPage = false, hostFocus, onKeyboardShift } = {}) {
    const doc = canvas.ownerDocument;
    const win = doc.defaultView ?? window;
    const textarea = doc.createElement('textarea');
    let plain = textarea;
    const appIme = mountAppIme(canvas, plain, send, IS_MAC);
    plain.wrap = 'off';
    plain.setAttribute('aria-label', 'Text input');
    plain.setAttribute('autocapitalize', 'sentences');
    doc.body.append(textarea);
    const listeners = new AbortController();
    const credentials = mountRuneCredentials(doc, listeners.signal, send);
    const { input, password } = credentials;
    const ownsEditor = target => target === textarea || target === input || target === password;
    const options = { signal: listeners.signal };
    const active = () => activeElementIn(canvas);
    let mirror = null;
    let domText = '';
    let crlfs = null;
    let composing = false;
    let marked = '';
    let compositionRevision = 0;
    let syncing = false;
    let domFocused = false;
    let pendingFieldBlur = false;
    let focusGen = 0;
    let reconcileRaf = 0;
    let reconcileTimer = 0;
    let reconcileFollowUp = false;
    const pressedPointers = new Map();
    const keyboard = !isPage && onKeyboardShift
        ? mountWindowKeyboard(canvas, listeners.signal, () => pressedPointers.size > 0, translation => {
            onKeyboardShift(translation);
            appIme.position();
        }) : null;
    const pointerEndTimers = new Map();
    let pointerGen = 0;

    function activeField() { return mirror ? (mirror.secure ? password : plain) : null; }

    function cancelReconcile() {
        if (reconcileRaf) {
            if (typeof win.cancelAnimationFrame === 'function') win.cancelAnimationFrame(reconcileRaf);
            else clearTimeout(reconcileRaf);
            reconcileRaf = 0;
        }
        if (reconcileTimer) {
            clearTimeout(reconcileTimer);
            reconcileTimer = 0;
        }
        reconcileFollowUp = false;
    }

    function clearPointerEndTimer(pid) {
        const id = pointerEndTimers.get(pid);
        if (id) {
            clearTimeout(id);
            pointerEndTimers.delete(pid);
        }
    }

    function clearAllPointerEndTimers() {
        for (const id of pointerEndTimers.values()) clearTimeout(id);
        pointerEndTimers.clear();
    }

    function reconcileFocus(clearPending = false) {
        if (listeners.signal.aborted || syncing) return false;
        if (pressedPointers.size > 0) return false;
        if (clearPending) pendingFieldBlur = false;
        const field = activeField();
        if (!mirror || !field || !domFocused || isPopupOpen?.()) return false;
        if (active() === field) return false;
        if (typeof doc.hasFocus === 'function' && !doc.hasFocus()) return false;
        if (doc.hidden) return false;
        pendingFieldBlur = false;
        domFocused = false;
        cancelReconcile();
        if (appIme.owns(field)) {
            composing = false;
            appIme.report(false);
        } else {
            send({ kind: 'fieldBlur', key: mirror.key });
        }
        return true;
    }

    function scheduleReconcile(followUp = false) {
        if (listeners.signal.aborted || !mirror || !domFocused) return;
        if (followUp) reconcileFollowUp = true;
        if (reconcileRaf) return;
        const field = activeField();
        if (reconcileTimer) {
            if (active() === field) return;
            clearTimeout(reconcileTimer);
            reconcileTimer = 0;
        }
        const gen = focusGen;
        const scheduleBackoff = idx => {
            if (idx >= RECONCILE_BACKOFF_MS.length || listeners.signal.aborted || gen !== focusGen) {
                pendingFieldBlur = false;
                reconcileFollowUp = false;
                return;
            }
            const cur = activeField();
            if (!mirror || !domFocused || active() !== cur) {
                reconcileFocus(true);
                return;
            }
            reconcileTimer = setTimeout(() => {
                reconcileTimer = 0;
                if (listeners.signal.aborted || gen !== focusGen) return;
                const last = idx + 1 >= RECONCILE_BACKOFF_MS.length;
                if (reconcileFocus(last)) return;
                if (!last && reconcileFollowUp && mirror && domFocused && active() === activeField()) {
                    scheduleBackoff(idx + 1);
                } else {
                    pendingFieldBlur = false;
                    reconcileFollowUp = false;
                }
            }, RECONCILE_BACKOFF_MS[idx]);
        };
        const run = () => {
            reconcileRaf = 0;
            if (listeners.signal.aborted || gen !== focusGen) return;
            const more = reconcileFollowUp;
            if (reconcileFocus(!more)) return;
            if (more && !listeners.signal.aborted && gen === focusGen && mirror && domFocused && active() === activeField()) {
                scheduleBackoff(0);
            } else {
                pendingFieldBlur = false;
                reconcileFollowUp = false;
            }
        };
        reconcileRaf = typeof win.requestAnimationFrame === 'function'
            ? win.requestAnimationFrame(run) : setTimeout(run, 0);
    }

    function checkFieldBlur() {
        if (!pendingFieldBlur) return;
        if (!reconcileFocus(false)) scheduleReconcile(true);
    }

    function reconcileOnActivity() {
        if (listeners.signal.aborted || syncing || !mirror || !domFocused || isPopupOpen?.()) return;
        if (active() === activeField()) return;
        reconcileFocus(false);
    }

    function releaseProxyFocus(field) {
        if (listeners.signal.aborted || mirror || active() !== field || isPopupOpen?.()) return;
        if (hostFocus && !hostFocus.focused) hostFocus.release();
        else if (!isPage) canvas.focus({ preventScroll: true });
        if (active() === field) field.blur?.();
    }

    const isTempClipboard = event => Boolean(event?.relatedTarget?.hasAttribute?.('data-rune-clipboard'));

    // QuickType, dictation and swipe input can deliver multiple edits before
    // the app syncs. Publish the new context before send() so a synchronous
    // clamp or rejection from the model always has the last word.
    function sendEdit(edit, nextText) {
        const {dom, crlfs: nextCRLFs} = normalizeTextarea(nextText);
        mirror = {...mirror, text: nextText, anchor: edit.anchor, focus: edit.focus};
        domText = dom;
        crlfs = nextCRLFs;
        send(edit);
    }

    function sendReplacement(preedit) {
        const value = plain.value;
        const caret = plain.selectionEnd;
        const edit = fieldReplacement(domText, value, preedit ? marked : '', caret);
        const start = domToRaw(edit.start, crlfs);
        const end = domToRaw(edit.end, crlfs);
        const position = index => {
            if (index <= edit.start) return domToRaw(index, crlfs);
            if (index <= edit.start + edit.text.length) return start + index - edit.start;
            const after = edit.end + index - edit.start - edit.text.length;
            return start + edit.text.length + domToRaw(after, crlfs) - end;
        };
        const backward = plain.selectionDirection === 'backward';
        const message = { kind: preedit ? 'preedit' : 'edit', key: mirror.key, base: mirror.base, expected: mirror.text,
            start, end, text: edit.text, anchor: position(backward ? caret : plain.selectionStart),
            focus: position(backward ? plain.selectionStart : caret) };
        if (preedit) send(message);
        else sendEdit(message, mirror.text.slice(0, start) + edit.text + mirror.text.slice(end));
    }

    for (const field of [textarea, input, password]) {
        const sentKeys = new Set();
        let shiftDown = false;
        const isSecure = field === password;
        field.hidden = true;
        field.inert = true;
        field.tabIndex = -1;
        field.inputMode = coarsePointer() ? 'none' : 'text';
        field.style.cssText = 'position:fixed;left:0;top:0;width:1px;height:1px;padding:0;border:0;opacity:0;font-size:16px;pointer-events:none';
        field.addEventListener('focus', () => {
            if (!listeners.signal.aborted && mirror && field === activeField()) {
                focusGen += 1;
                domFocused = true;
                pendingFieldBlur = false;
                cancelReconcile();
                if (appIme.owns(field)) appIme.report(true);
            }
        }, options);
        const onFieldLostFocus = event => {
            if (listeners.signal.aborted || syncing || !mirror || field !== activeField() || isTempClipboard(event)) return;
            pendingFieldBlur = true;
            queueMicrotask(checkFieldBlur);
        };
        field.addEventListener('blur', event => {
            if (isTempClipboard(event)) return;
            sentKeys.clear();
            shiftDown = false;
            if (appIme.owns(field)) {
                composing = false;
                appIme.report(false);
            }
            onFieldLostFocus(event);
        }, options);
        field.addEventListener('focusout', onFieldLostFocus, options);
        field.addEventListener('keyup', event => {
            shiftDown = event.shiftKey;
            if (sentKeys.delete(event.code)) send({ ...keyEvent(event), kind: 'keyup', field: true });
        }, options);
        field.addEventListener('compositionstart', () => {
            if (field !== activeField()) return;
            composing = true;
            marked = '';
            compositionRevision++;
            if (appIme.owns(field)) appIme.start();
        }, options);
        field.addEventListener('compositionupdate', event => {
            if (field !== activeField()) return;
            composing = true;
            if (appIme.owns(field)) appIme.update(event.data);
            else if (!isSecure) {
                marked = event.data ?? '';
                const current = ++compositionRevision;
                queueMicrotask(() => {
                    if (current === compositionRevision && composing && field === activeField() && !listeners.signal.aborted) {
                        sendReplacement(true);
                    }
                });
            }
        }, options);
        field.addEventListener('compositionend', event => {
            if (field !== activeField()) return;
            composing = false;
            compositionRevision++;
            marked = '';
            if (appIme.owns(field)) appIme.end(event);
            else if (!isSecure) {
                if (plain.value !== domText) sendReplacement(false);
                else send({ kind: 'selection', key: mirror.key, base: mirror.base, expected: mirror.text, ...selection() });
            } else acceptInput(field);
        }, options);
        field.addEventListener('input', event => {
            if (field !== activeField() && field !== textarea) {
                credentials.acceptInactive(field);
                return;
            }
            if (appIme.owns(field)) appIme.input(event, composing);
            else if ((composing || event.isComposing) && !isSecure && field === activeField()) {
                composing = true;
                compositionRevision++;
                sendReplacement(true);
            } else if (!composing && !event.isComposing) acceptInput(field, event);
        }, options);
        field.addEventListener('beforeinput', event => {
            if (mirror && field !== activeField()) return;
            const type = event.inputType;
            const history = type === 'historyUndo' || type === 'historyRedo';
            const newline = type === 'insertLineBreak' || type === 'insertParagraph';
            if (history || (newline && !appIme.owns(field))) {
                event.preventDefault();
                if (composing || event.isComposing) return;
                if (history) {
                    const mac = isMac();
                    send({kind: 'key', key: 'z', code: 'KeyZ', isMac: mac, field: true,
                        cmd: mac, ctrl: !mac, shift: type === 'historyRedo'});
                } else {
                    send({kind: 'key', key: 'Enter', code: 'Enter', isMac: IS_MAC, field: true,
                        shift: !!(event.shiftKey || shiftDown)});
                }
                if (!mirror) releaseProxyFocus(field);
                return;
            }
            if (composing || event.isComposing) return;
            if (appIme.owns(field)) {
                appIme.beforeInput(event);
                return;
            }
            const inField = Boolean(mirror);
            const after = !inField ? () => releaseProxyFocus(field) : undefined;
            if (!inField && event.inputType === 'insertText' && event.data === ' ') {
                event.preventDefault();
                send({ kind: 'key', key: ' ', code: 'Space', field: true, isMac: IS_MAC });
                after?.();
                return;
            }
            if (event.inputType?.startsWith('delete')) {
                const forward = event.inputType.endsWith('Forward');
                if (isSecure || !inField) {
                    const keyName = forward ? 'Delete' : 'Backspace';
                    if (send({ kind: 'key', key: keyName, code: keyName, alt: event.inputType.includes('Word'), field: true, isMac: IS_MAC })) {
                        event.preventDefault();
                    }
                    after?.();
                } else {
                    const atStart = field.selectionStart === 0 && field.selectionEnd === 0;
                    const atEnd = field.selectionStart === field.value.length && field.selectionEnd === field.value.length;
                    if (atStart && !forward) {
                        event.preventDefault();
                        send({ kind: 'key', key: 'Backspace', code: 'Backspace', alt: event.inputType.includes('Word'), field: true, isMac: IS_MAC });
                    } else if (atEnd && forward) {
                        event.preventDefault();
                        send({ kind: 'key', key: 'Delete', code: 'Delete', alt: event.inputType.includes('Word'), field: true, isMac: IS_MAC });
                    }
                }
            }
        }, options);
        field.addEventListener('keydown', event => {
            shiftDown = event.shiftKey;
            if (mirror && field !== activeField()) return;
            if (composing || event.isComposing || event.keyCode === 229) return;
            if (!hostFocus && placeEditor && !appIme.owns(field) && event.key === 'Tab' && !event.ctrlKey && !event.metaKey && !event.altKey) return;
            const inField = Boolean(mirror);
            // Navigation and undo operate on the full model, beyond the mirrored window.
            // Copy, cut and paste arrive as separate browser clipboard events.
            const chord = (event.metaKey || event.ctrlKey) && !event.getModifierState?.('AltGraph');
            if (inField && chord && ['c', 'v', 'x'].includes(String(event.key ?? '').toLowerCase())) return;
            const editing = ['Enter', 'Tab', 'Escape', 'PageUp', 'PageDown', 'Home', 'End',
                'ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown'];
            if (!inField) {
                // Hidden proxy still focused for a turn after blur: Space & control keys go to Rune (#2590).
                editing.push(...FIELD_CONTROL_KEYS);
            } else if (isSecure) {
                editing.push('Backspace', 'Delete');
            } else {
                // Boundary Backspace (offset 0, #1514) and Delete (at end, #1584) fire no DOM input event.
                if (field.selectionStart === 0 && field.selectionEnd === 0) editing.push('Backspace');
                if (field.selectionStart === field.value.length && field.selectionEnd === field.value.length) editing.push('Delete');
            }
            const functionKey = FUNCTION_KEY.test(event.key) && !browserShortcut(event, inField);
            const mediaKey = MEDIA_KEYS.includes(event.key);
            const browserNavKey = BROWSER_NAV_KEYS.includes(event.key);
            const printableAfterBlur = !inField && !chord && typeof event.key === 'string'
                && Array.from(event.key).length === 1 && !/[\u0000-\u001f\u007f-\u009f]/.test(event.key);
            if (!chord && !functionKey && !mediaKey && !browserNavKey && !printableAfterBlur && !editing.includes(event.key)) return;
            const isBrowser = browserShortcut(event, inField);
            sentKeys.add(event.code);
            const handled = send({ ...keyEvent(event), field: true });
            // Let browser shortcuts pass through focused inputs unless consumed (#2613).
            if (handled || (!isBrowser && !(event.key === 'Tab' && hostFocus?.exiting))) event.preventDefault();
            if (!inField) releaseProxyFocus(field);
        }, options);
    }

    const finishPointer = (pid, gen) => {
        if (gen === undefined || pressedPointers.get(pid) !== gen) return;
        clearPointerEndTimer(pid);
        pressedPointers.delete(pid);
        keyboard?.update();
        if (listeners.signal.aborted) return;
        if (pendingFieldBlur) queueMicrotask(checkFieldBlur);
        else if (mirror && domFocused && active() !== activeField()) queueMicrotask(reconcileOnActivity);
    };
    win.addEventListener('pointerdown', event => {
        if (typeof event.pointerId === 'number') {
            clearPointerEndTimer(event.pointerId);
            pressedPointers.set(event.pointerId, ++pointerGen);
        }
    }, { ...options, capture: true, passive: true });
    const captureEnd = event => {
        const pid = event.pointerId;
        const gen = typeof pid === 'number' ? pressedPointers.get(pid) : undefined;
        if (gen !== undefined) {
            clearPointerEndTimer(pid);
            pointerEndTimers.set(pid, setTimeout(() => {
                pointerEndTimers.delete(pid);
                finishPointer(pid, gen);
            }, 0));
        } else if (pendingFieldBlur) {
            queueMicrotask(checkFieldBlur);
        }
    };
    const bubbleEnd = event => {
        const pid = event.pointerId;
        if (typeof pid === 'number') finishPointer(pid, pressedPointers.get(pid));
    };
    for (const type of ['pointerup', 'pointercancel']) {
        win.addEventListener(type, captureEnd, { ...options, capture: true, passive: true });
        win.addEventListener(type, bubbleEnd, { ...options, passive: true });
    }
    doc.addEventListener('focusin', event => {
        if (listeners.signal.aborted || syncing || !mirror || !domFocused || isPopupOpen?.()) return;
        if (event.target === activeField() || event.target?.hasAttribute?.('data-rune-clipboard')) return;
        pendingFieldBlur = true;
        queueMicrotask(checkFieldBlur);
    }, options);
    for (const type of ['keydown', 'wheel', 'pointermove']) {
        win.addEventListener(type, reconcileOnActivity, { ...options, capture: true, passive: true });
    }
    win.addEventListener('blur', () => {
        pendingFieldBlur = false;
        clearAllPointerEndTimers();
        pressedPointers.clear();
    }, options);
    win.addEventListener('focus', () => {
        if (mirror && domFocused && active() !== activeField()) scheduleReconcile(false);
    }, options);
    doc.addEventListener('visibilitychange', () => {
        if (doc.hidden) {
            pendingFieldBlur = false;
            clearAllPointerEndTimers();
            pressedPointers.clear();
        } else if (mirror && domFocused && active() !== activeField()) {
            scheduleReconcile(false);
        }
    }, options);

    function selection() {
        const backward = plain.selectionDirection === 'backward';
        const rawStart = domToRaw(plain.selectionStart, crlfs);
        const rawEnd = domToRaw(plain.selectionEnd, crlfs);
        return {
            anchor: backward ? rawEnd : rawStart,
            focus: backward ? rawStart : rawEnd
        };
    }

    function applyDomSelection(anchor, focus) {
        const domAnchor = rawToDom(anchor, crlfs);
        const domFocus = rawToDom(focus, crlfs);
        const start = Math.min(domAnchor, domFocus), end = Math.max(domAnchor, domFocus);
        const dir = domAnchor > domFocus ? 'backward' : 'forward';
        if (plain.selectionStart !== start || plain.selectionEnd !== end || plain.selectionDirection !== dir) {
            plain.setSelectionRange(start, end, dir);
        }
    }

    function acceptInput(field, event) {
        if (!mirror || field !== activeField() || (field === textarea && field !== active())) {
            if (!mirror || field !== activeField()) field.value = '';
            return;
        }
        if (field === password) {
            const kind = secureKind(event, password);
            const text = password.value;
            password.value = '';
            if (mirror.secure && (kind === 'secure_replace' || text)) {
                send({ kind: 'insert', key: mirror.key, text, ...(kind === 'secure_replace' ? { replace: true } : {}) });
            }
        } else if (!mirror.secure) {
            const domValue = plain.value;
            if (domValue !== domText) {
                if (crlfs || field === input) sendReplacement(false);
                else sendEdit({ kind: 'edit', key: mirror.key, base: mirror.base, expected: mirror.text,
                    text: domValue, ...selection() }, domValue);
                // Resync hidden textarea if Rune's on_input_change rejected or cleared the edit (#1504).
                if (mirror && !mirror.secure && plain.value !== domText) {
                    plain.value = domText;
                    applyDomSelection(mirror.anchor, mirror.focus);
                }
            }
        }
    }

    const selected = () => {
        if (syncing || composing || !mirror || mirror.appIme || mirror.secure || active() !== plain || plain.value !== domText) return;
        const { anchor, focus } = selection();
        if (anchor !== mirror.anchor || focus !== mirror.focus) {
            send({ kind: 'selection', key: mirror.key, base: mirror.base, expected: mirror.text, anchor, focus });
        }
    };
    textarea.addEventListener('select', selected, options);
    input.addEventListener('select', selected, options);
    doc.addEventListener('selectionchange', selected, options);

    function focusProxy(field, force = false) {
        focusGen += 1;
        pendingFieldBlur = false;
        cancelReconcile();
        field.inert = false;
        field.hidden = false;
        // Set inputMode before focus() so iOS Safari evaluates the keyboard mode immediately (#2276).
        field.inputMode = mirror?.inputMode || 'text';
        if (force || active() !== field) field.focus({ preventScroll: true });
        if (active() === field) {
            domFocused = true;
            if (appIme.owns(field)) appIme.report(true);
        }
        if (mirror && !mirror.appIme && !mirror.secure && !composing) applyDomSelection(mirror.anchor, mirror.focus);
    }

    return {
        activeEditor() { return activeField(); },
        appImeActive() { return !composing && appIme.owns(textarea); },
        ownsEditor,
        isComposing() { return composing; },
        clipboardTarget(target) {
            if (target !== active() || !mirror) return null;
            if (target === password && mirror.secure) return 'password';
            if (target !== plain || composing || mirror.secure) return null;
            selected();
            return 'plain';
        },
        activate(force = false) {
            if (isPopupOpen?.()) return;
            const field = activeField();
            if (field) focusProxy(field, force);
        },
        onVisualViewport(visual) {
            keyboard?.viewport(visual);
            appIme.position();
            if (mirror && domFocused && active() !== activeField()) scheduleReconcile(false);
        },
        sync(next, activate = false) {
            keyboard?.sync(next);
            const ownedFocus = ownsEditor(active());
            const ordinaryInput = next?.singleLine && !next.appIme && !next.secure &&
                ((next.inputMode || 'text') !== 'text' || next.autofill);
            const nextPlain = ordinaryInput ? input : textarea;
            const canvasFocused = active() === canvas;
            if (composing && mirror && next?.key === mirror.key && next.secure === mirror.secure
                && Boolean(next.appIme) === Boolean(mirror.appIme) && plain === nextPlain) {
                if (next.appIme) appIme.sync(next);
                else applyEnterKeyHint(activeField(), next.inputMode, next.secure, next.enterKeyHint);
                return;
            }
            syncing = true;
            try {
                composing = false;
                compositionRevision++;
                marked = '';
                mirror = next;
                plain = nextPlain;
                appIme.sync(next);
                const norm = next && !next.appIme && !next.secure ? normalizeTextarea(next.text) : { dom: '', crlfs: null };
                domText = norm.dom;
                crlfs = norm.crlfs;
                const proxy = activeField();
                credentials.sync(proxy, next);
                for (const field of [textarea, input, password]) {
                    if (field !== proxy || !next || next.appIme) field.removeAttribute('enterkeyhint');
                }
                textarea.hidden = textarea.inert = proxy !== textarea;
                if (proxy !== textarea) textarea.value = '';
                for (const field of [input, textarea]) {
                    field.setAttribute('aria-label', field === proxy && next.label || 'Text input');
                }
                password.setAttribute('aria-label', next?.secure && next.label || 'Password input');
                if (!next) {
                    focusGen += 1;
                    pendingFieldBlur = false;
                    domFocused = false;
                    cancelReconcile();
                    plain.value = '';
                    const idleMode = coarsePointer() ? 'none' : 'text';
                    textarea.inputMode = input.inputMode = idleMode;
                    password.inputMode = idleMode;
                } else {
                    const activeProxy = next.secure ? password : plain;
                    applyInputSemantics(activeProxy, next.inputMode, next.autofill, next.secure,
                        next.appIme ? '' : next.enterKeyHint);
                    if (!next.secure) {
                        if (plain.value !== domText) plain.value = domText;
                        applyDomSelection(next.anchor, next.focus);
                    } else {
                        plain.value = '';
                    }
                }
                const target = next ? (next.secure ? password : plain) : canvas;
                placeEditor?.(next && !next.appIme ? target : null, next?.appIme ? undefined : next?.key);
                // Reclaim focus from canvas or activate when editing (skip while popup menu is open, #1463/#1805).
                if (!isPopupOpen?.()) {
                    if (next && (ownedFocus || activate || (canvasFocused && !pendingFieldBlur))) {
                        focusProxy(target, activate);
                    } else if (!next && ownedFocus && active() !== canvas) {
                        if (hostFocus && !hostFocus.focused) hostFocus.release();
                        else if (!isPage) canvas.focus({ preventScroll: true });
                        if (ownsEditor(active())) active().blur?.();
                    } else if (next && active() === target) {
                        domFocused = true;
                    }
                }
            } finally {
                syncing = false;
            }
        },
        dispose() {
            listeners.abort();
            cancelReconcile();
            clearAllPointerEndTimers();
            pressedPointers.clear();
            appIme.sync(null);
            mirror = null;
            domText = '';
            crlfs = null;
            textarea.value = '';
            textarea.remove();
            credentials.dispose();
        }
    };
}

// The caller initializes the WASI Preview 1 reactor once, e.g. with wasi.initialize(instance).
// Its Swift entry point creates the same WebAppHost as a standalone WASI command.
export function mountRuneBrowser(canvas, instance, options = {}) {
    return mountRuneIslands(canvas, instance, options, mountRuneCanvas);
}

function mountRuneCanvas(canvas, instance, { backend, shaderDirectory, resizeTo, drawEffect, drawGPUEffect }, islands) {
    const wasm = guardRuneExports(instance.exports, () => canvas);
    const shared = islands?.child ? islands.services : null;
    let navigation = null;
    const lotties = shared ? shared.lotties : wasm.rune_web_lottie_enable && createRuneLottieLoader(wasm);
    const math = shared ? shared.math : wasm.rune_web_math_enable && createRuneMathLoader(wasm);
    const wasmWorkers = shared ? shared.wasmWorkers : wasm.rune_web_worker_next && createRuneWasmWorkers(wasm);
    const fileTransport = shared ? shared.fileTransport : createRuneFileTransport(wasm, {
        get: id => pickedFiles.get(id),
        claim: claimPickedFile, release: releasePickedFile,
        read: readPickedFile, write: writePickedFile
    });
    const images = shared ? shared.images : wasm.rune_web_image_enable && createRuneImageDecoder(() => wasm);
    const encoder = new TextEncoder();
    const decoder = new TextDecoder();
    // Older reactors only export CPU frames. Explicit selection remains available for headless comparisons.
    const implicitBackend = backend === undefined && Boolean(wasm.rune_web_scene);
    const automatic = implicitBackend && (!drawGPUEffect || Boolean(drawEffect));
    const preferredGPU = drawGPUEffect || (!drawEffect && navigator.gpu && !globalThis.__runeForceWebGL) ? 'webgpu' : 'webgl2';
    backend ??= wasm.rune_web_scene ? preferredGPU : 'cpu';
    if (drawGPUEffect && !drawEffect && backend === 'webgl2') throw Error('A WebGPU effect requires WebGPU');
    if (drawEffect && !drawGPUEffect && backend === 'webgpu') throw Error('Provide drawGPUEffect for WebGPU effects');
    if (!['webgpu', 'webgl2', 'cpu'].includes(backend)) throw new Error('Unknown Rune browser backend: ' + backend);
    if (backend !== 'cpu' && !wasm.rune_web_scene) throw new Error('The reactor does not export rune_web_scene');
    let layout, config, video, recorder, externalSurfaces;
    try {
        wasm.rune_web_enable();
        recorder = shared ? shared.recorder : createRuneRecorderHost(wasm, {
            doc: canvas?.ownerDocument ?? globalThis.document, wake: () => frames.request(),
        });
        video = shared ? shared.video : createRuneVideoHost(wasm, {doc: canvas?.ownerDocument ?? globalThis.document, wake: () => frames.request()});
        externalSurfaces = shared ? shared.externalSurfaces : createRuneSurfaceHost(wasm, {
            doc: canvas?.ownerDocument, wake: () => frames.request(), mediaElement: video?.mediaElement
        });
        if (backend !== 'cpu') {
            wasm.rune_web_enable_atlas_patches?.();
            wasm.rune_web_enable_image_pages?.();
            wasm.rune_web_enable_glyph_pages?.();
        }
        if (backend !== 'cpu') {
            wasm.rune_web_enable_cycle_patches?.();
            wasm.rune_web_enable_loop_patches?.();
        }
        wasm.rune_web_image_enable?.();
        wasm.rune_web_lottie_enable?.();
        wasm.rune_web_math_enable?.();
        if (wasm.__main_void() !== 0) throw new Error('Rune application failed to start');
        externalSurfaces?.drain();
        wasm.rune_web_enable_accessibility_patches?.();
        const count = wasm.rune_web_config?.();
        config = count ? JSON.parse(decoder.decode(new Uint8Array(wasm.memory.buffer, wasm.rune_web_buffer(0), count))) : {};
        layout = selectRuneCanvas(canvas, config);
        canvas = layout.canvas;
        if (islands && !shared) Object.assign(islands.services, {canvas, lotties, math, wasmWorkers, images, fileTransport, video, recorder, externalSurfaces});
    } catch (error) {
        if (!shared) externalSurfaces?.dispose();
        if (!shared) disposeRuneSpeech(wasm.memory);
        if (!shared) recorder?.dispose();
        if (!shared) video?.dispose();
        wasm.rune_web_dispose?.();
        throw error;
    }
    const page = layout.page;
    // `App.devState`: restore a reload's snapshot before the first frame and save on reload (2f975a394).
    const devState = mountRuneDevState(wasm, { encoder, decoder });
    // Declared before any event can reach `syncKeepAwake`.
    const wakeLock = typeof wasm.rune_web_keep_awake === 'function'
        ? createRuneWakeLock({ doc: canvas.ownerDocument, nav: canvas.ownerDocument?.defaultView?.navigator ?? globalThis.navigator })
        : null;
    const transparent = Boolean(config.transparent);
    const terminalLoss = config.gpuLossPolicy === 'terminal';
    const fullWindow = wasm.rune_web_full_window?.();
    const embedded = Boolean(shared || (!page && !isFullWindow(config, fullWindow ?? layout.full)));
    const startPolicy = webStart(config, fullWindow ?? layout.full, globalThis.RUNE_CPU_FIRST);
    if (implicitBackend && embedded && startPolicy === 'only') backend = 'cpu';
    if (backend !== 'cpu' && wasm.rune_web_scene_result) wasm.rune_web_enable_gpu_pose?.();
    const nextRecoveryDelay = recoveryDelay();
    let recoveryTimer, lossHarnessTimer, surfaceRetry;
    let surfaceFailures = 0;
    if (!page && (layout.full || config.canvasId || config.fitContentHeight) && resizeTo === undefined) resizeTo = canvas;
    let cpu = backend === 'cpu' ? canvas.getContext('2d', { alpha: transparent }) : null;
    if (backend === 'cpu' && !cpu) {
        if (!shared) externalSurfaces?.dispose();
        if (!shared) disposeRuneSpeech(wasm.memory);
        if (!shared) recorder?.dispose();
        if (!shared) video?.dispose();
        layout.dispose();
        wasm.rune_demo_frame?.(0);
        wasm.rune_web_dispose?.();
        throw new Error('Rune needs a 2D canvas context for CPU rendering');
    }
    const surfaceTiming = (wasm.rune_web_surface_submission && wasm.rune_web_surface_complete) || video || externalSurfaces ? {
        mediaElement: video?.mediaElement,
        externalSurfaces,
        submitted: () => wasm.rune_web_surface_submission?.() ?? 0,
        completed: (id, success) => wasm.rune_web_surface_complete?.(id, Number(success))
    } : null;
    let gpu, sources, observer, restoreNaturalSize, restoredBeforeFirstDraw;
    const autoSize = !page && backend !== 'cpu' && resizeTo === undefined && CSS.supports('contain-intrinsic-size', '1px');
    let underlay, transferCPU, cpuFirst = false, handover;
    let gpuStartup, firstCPUFrameBlocked = false;
    function endHandover() {
        handover?.barrier.abort();
        handover = null;
    }
    let lost = false;
    let failedTerminal = false;
    let force = true;
    let scale = 1;
    let lastSize, lastInsets;
    // `App.testIdAttribute` (320e59160) and `App.webAutomation` (efdfd97e1) reach the mirror through the config.
    const accessibility = wasm.rune_web_accessibility
        ? mountRuneAccessibility(canvas, send, Boolean(page), {
            testIdAttribute: config.testIdAttribute, automation: config.webAutomation,
            appImeActive: () => fields.appImeActive(),
            preserveHostFocus: !page && config.preserveHostFocus,
            embedded: Boolean(shared || (!layout.full && !page)),
            clickThroughEmpty: Boolean(config.clickThroughEmpty)
        })
        : null;
    let syncClickThrough, autoscroll, clearLinkDrag;
    const cursor = wasm.rune_web_cursor && mountRuneCursor(canvas);
    const listeners = new AbortController();
    const options = { signal: listeners.signal };
    let popup = null;
    const touchHandles = wasm.rune_web_touch_handles && mountTouchHandles(canvas, send, listeners.signal);
    const applyFullScreen = wasm.rune_web_fullscreen &&
        mountFullScreen(canvas, Boolean(config.canvasId), listeners.signal, send);
    let nativeViews = null;
    const hostFocus = !page && config.preserveHostFocus
        ? mountHostFocus(canvas, accessibility?.root, listeners.signal, send,
            () => fields.activeEditor(), () => Boolean(popup?.isOpen()),
            node => !!nativeViews?.contains(node) || !!touchHandles?.contains(node), () => nativeViews?.layer) : null;
    let keyboardTranslation = '';
    const fields = mountRuneFields(canvas, send, accessibility?.attachEditor, {
        onKeyboardShift: layout.full && !page ? translation => {
            keyboardTranslation = translation;
            invalidateCanvasRect();
            underlay?.place();
            if (accessibility?.root) accessibility.root.style.translate = translation;
            if (webImagesLayer) webImagesLayer.style.translate = translation;
            nativeViews?.translate(translation);
            touchHandles?.position();
        } : null,
        isPopupOpen: () => Boolean(popup?.isOpen?.()),
        isPage: Boolean(page), hostFocus
    });
    if (wasm.rune_web_native_views) {
        nativeViews = mountNativeViews(canvas, wasm.memory, send, {
            fields, a11y: accessibility?.root, hostFocus, page,
            embedded: !layout.full && !page, signal: listeners.signal,
            menuOpen: () => Boolean(popup?.isOpen())
        });
    }
    popup = wasm.rune_web_popup ? mountRunePopup(canvas, send, fields, listeners.signal, hostFocus) : null;
    if (wasm.rune_web_autoscroll) {
        autoscroll = mountRuneAutoscroll(canvas, accessibility?.root, fields, listeners.signal, {
            key(event, field) { send({ ...keyEvent(event), field }); },
            disarm() { popup?.disarm(); clearLinkDrag?.(); },
            changed() { syncClickThrough?.(); }
        });
    }
    const clipboard = wasm.rune_web_clipboard && mountRuneClipboard(canvas, fields, send, () => {
        const size = wasm.rune_web_clipboard();
        if (!size) return null;
        const bytes = new Uint8Array(wasm.memory.buffer, wasm.rune_web_buffer(0), size);
        return JSON.parse(decoder.decode(bytes));
    }, listeners.signal, {
        allowDocumentPaste: !shared && (layout.full || page) && !config.clickThroughEmpty && !hostFocus,
        suppressPaste: () => autoscroll?.suppressPaste,
        clipboardImage(id, mode) {
            if (!wasm.rune_web_clipboard_image) return null;
            const size = wasm.rune_web_clipboard_image(Number(id), mode);
            if (!size || mode === 0) return size !== 0;
            const ptr = wasm.rune_web_buffer(0);
            const view = new Uint8Array(wasm.memory.buffer, ptr, size);
            // Reactor storage can be reused immediately after returning.
            if (mode === 2) return { png: new Uint8Array(view) };
            if (size < 12) return null;
            const header = new DataView(view.buffer, ptr, 12);
            return { width: header.getUint32(0, true), height: header.getUint32(4, true),
                premul: header.getUint32(8, true) !== 0, bytes: new Uint8Array(view.subarray(12)) };
        },
        // Canvas drop routing (bf28c3b5a): the host answers each drag event with an effect/claim word.
        dropState: () => wasm.rune_web_drop_state?.() ?? 0,
        surfaces: accessibility?.root ? [accessibility.root] : [],
        isSurface: target => target === canvas || target === accessibility?.root
            || touchHandles?.contains(target) || (!!target?.nodeType && !!accessibility?.root?.contains(target)),
        point: event => {
            if (!Number.isFinite(event.clientX) || !Number.isFinite(event.clientY)) return null;
            if (page) return { x: event.clientX, y: event.clientY };
            const rect = canvas.getBoundingClientRect();
            if (!rect.width || !rect.height) return null;
            return { x: (event.clientX - rect.left) * canvas.width / (rect.width * scale),
                     y: (event.clientY - rect.top) * canvas.height / (rect.height * scale) };
        },
    });
    const initialTab = canvas.getAttribute('tabindex');
    if (initialTab === null) canvas.tabIndex = accessibility && !hostFocus ? -1 : 0;
    const started = runePageNow();
    const now = () => (runePageNow() - started) / 1000;
    function publishLayers(renderer, full, afterTrim = false) {
        if (!wasm.rune_web_cached_layers) return;
        const entries = renderer.takeCachedLayers?.(full);
        if (!entries) return;
        if (entries.length) {
            const address = wasm.rune_web_buffer(entries.byteLength);
            new Uint32Array(wasm.memory.buffer, address, entries.length).set(entries);
        }
        const count = entries.length / 4;
        wasm.rune_web_cached_layers(afterTrim ? ~count : count);
    }

    function trimGPU() {
        const mode = wasm.rune_web_take_gpu_trim?.();
        const renderer = gpu?.frameRenderer;
        if (!mode || !renderer?.trim(mode)) return false;
        publishLayers(renderer, true, true);
        return true;
    }

    const frames = mountRuneFrameClock(wasm.memory, tick,
        () => {
            trimGPU();
            return wasm.rune_web_next_wake?.(now()) ?? 0;
        }, runePageNow,
        () => wasm.rune_web_live_pending?.() ?? true, {
            hidden: canvas.ownerDocument.hidden,
            pollVisible: wasm.rune_web_poll_visible && (() => {
                const delay = wasm.rune_web_poll_visible(now());
                const evicted = trimGPU();
                islands?.requestSync();
                if (evicted) return 0;
                if (delay > 0) {
                    // A quiet poll can still queue a decode or issue shell commands.
                    drainDecoders();
                    syncWindowTitle();
                    clipboard?.drain();
                    syncPopup();
                    syncFileDialog();
                    syncShares();
                    syncPointerLock();
                    if (drainExternalLinks(wasm, canvas.ownerDocument, encoder, decoder, navigation)) return 0;
                    navigation?.sync();
                }
                return delay;
            }),
            pollHidden: wasm.rune_web_poll_hidden && (() => {
                const delay = wasm.rune_web_poll_hidden(now());
                if (trimGPU()) force = true;
                drainDecoders();
                clipboard?.drain();
                islands?.requestSync();
                return delay;
            })
        });
    const coverage = mountRuneCanvasCoverage(canvas, wasm, frames, covered => {
        if (!gpu?.releaseSurface || !wasm.rune_web_poll_hidden) return false;
        if (covered) gpu.releaseSurface();
        // Revealing an empty swap chain requires a complete new frame even
        // when the app has no damage and the previous frame was at rest.
        force = true;
        return !covered;
    });
    const gpuPage = islands?.services ?? {};
    const captures = mountRuneCaptures(wasm, canvas, () => frames.request(),
        {page: gpuPage, glSources: () => sources, surfaceTiming});
    let presented = false;
    const fonts = wasm.rune_web_fonts_changed && mountRuneTextFonts(wasm.memory, canvas.ownerDocument, () => {
        wasm.rune_web_fonts_changed();
        force = true;
        frames.request();
    }, wasm.rune_web_font_response && ((path, bytes) => {
        const key = encoder.encode(path);
        const size = bytes?.byteLength ?? 0;
        const pointer = wasm.rune_web_buffer(key.length + size);
        const memory = new Uint8Array(wasm.memory.buffer, pointer, key.length + size);
        memory.set(key);
        if (size) memory.set(bytes, key.length);
        if (wasm.rune_web_font_response(key.length, size)) {
            wasm.rune_web_fonts_changed();
            force = true;
            frames.request();
        }
    }), wasm.rune_web_late_font && (bytes => {
        const pointer = wasm.rune_web_buffer(bytes.length);
        if (!pointer) return false;
        new Uint8Array(wasm.memory.buffer, pointer, bytes.length).set(bytes);
        return Boolean(wasm.rune_web_late_font(bytes.length));
    }));
    const stopSpelling = wasm.rune_web_spelling_changed && mountRuneSpelling(wasm.memory, canvas.ownerDocument, () => {
        wasm.rune_web_spelling_changed();
        frames.request();
    });
    let idleRequest = null;

    // Optional WebImageDraw DOM overlay (#2637), feature-detected via `wasm.rune_web_web_images`.
    let webImagesLayer = null;
    const webImageNodes = new Map();
    function ensureWebImagesLayer() {
        if (webImagesLayer) return webImagesLayer;
        const doc = canvas.ownerDocument;
        const layer = doc.createElement('div');
        layer.setAttribute('data-rune-web-images', '');
        layer.setAttribute('aria-hidden', 'true');
        if (page) {
            layer.style.cssText = 'position:absolute;left:0;top:0;width:100%;height:0;overflow:hidden;overflow:clip;pointer-events:none;z-index:1;';
        } else if (!layout.full && canvas.parentElement) {
            layer.style.cssText = 'position:absolute;inset:0;overflow:hidden;pointer-events:none;z-index:1;';
        } else {
            layer.style.cssText = 'position:fixed;inset:0;overflow:hidden;pointer-events:none;z-index:1;';
        }
        if (accessibility?.root?.parentElement) accessibility.root.parentElement.insertBefore(layer, accessibility.root);
        else canvas.after(layer);
        if (keyboardTranslation) layer.style.translate = keyboardTranslation;
        webImagesLayer = layer;
        return layer;
    }
    function syncWebImages() {
        if (typeof wasm.rune_web_web_images !== 'function') return;
        const size = wasm.rune_web_web_images();
        if (!size) return;
        const items = JSON.parse(decoder.decode(new Uint8Array(wasm.memory.buffer, wasm.rune_web_buffer(0), size)));
        if (!Array.isArray(items) || !items.length) {
            if (webImagesLayer) {
                for (const entry of webImageNodes.values()) (entry.clips[0] ?? entry.img).remove();
                webImageNodes.clear();
                webImagesLayer.remove();
                webImagesLayer = null;
            }
            return;
        }
        const doc = canvas.ownerDocument;
        const layer = ensureWebImagesLayer();
        const seen = new Set();
        let cursorNode = layer.firstElementChild;
        for (const item of items) {
            seen.add(item.id);
            let entry = webImageNodes.get(item.id);
            if (!entry) {
                const img = doc.createElement('img');
                img.alt = '';
                img.decoding = 'async';
                img.draggable = false;
                img.setAttribute('aria-hidden', 'true');
                img.setAttribute('data-rune-web-image', String(item.id));
                entry = { img, clips: [], url: '' };
                webImageNodes.set(item.id, entry);
            }
            const specs = [];
            if (item.c) specs.push([item.c[0], item.c[1], item.c[2], item.c[3], 0, 0, 0, 0]);
            if (item.rc) for (const rc of item.rc) specs.push(rc);
            const dropped = entry.clips.length > specs.length ? entry.clips.splice(specs.length) : [];
            while (entry.clips.length < specs.length) entry.clips.push(doc.createElement('div'));
            const rootEl = entry.clips.length > 0 ? entry.clips[0] : entry.img;
            if (cursorNode === rootEl) cursorNode = cursorNode.nextElementSibling;
            else while (cursorNode && (cursorNode === entry.img || dropped.includes(cursorNode))) cursorNode = cursorNode.nextElementSibling;
            for (let k = 0; k < entry.clips.length; k++) {
                const nextChild = k + 1 < entry.clips.length ? entry.clips[k + 1] : entry.img;
                if (nextChild.parentElement !== entry.clips[k]) entry.clips[k].insertBefore(nextChild, null);
            }
            if (rootEl.parentElement !== layer || rootEl.nextElementSibling !== cursorNode) {
                layer.insertBefore(rootEl, cursorNode);
            }
            for (const old of dropped) old.remove();
            let ox = 0, oy = 0;
            for (let k = 0; k < specs.length; k++) {
                const [cx, cy, cw, ch, tl, tr, br, bl] = specs[k];
                const el = entry.clips[k];
                let css = `position:absolute;left:${cx - ox}px;top:${cy - oy}px;width:${cw}px;height:${ch}px;overflow:hidden;pointer-events:none;`;
                if (tl || tr || br || bl) css += `border-radius:${tl}px ${tr}px ${br}px ${bl}px;`;
                if (el.style.cssText !== css) el.style.cssText = css;
                ox = cx; oy = cy;
            }
            if (entry.url !== item.u) {
                entry.url = item.u;
                entry.img.src = item.u;
            }
            const [x, y, w, hPx] = item.r;
            const fit = item.f ?? 'fill';
            const pos = item.p ?? '50% 50%';
            let css = item.m
                ? `position:absolute;left:0;top:0;width:${w}px;height:${hPx}px;transform-origin:0 0;transform:matrix(${item.m[0]},${item.m[1]},${item.m[2]},${item.m[3]},${item.m[4] - ox},${item.m[5] - oy});`
                : `position:absolute;left:${x - ox}px;top:${y - oy}px;width:${w}px;height:${hPx}px;`;
            css += `display:block;margin:0;padding:0;border:0;max-width:none;max-height:none;object-fit:${fit};object-position:${pos};pointer-events:none;user-select:none;-webkit-user-select:none;-webkit-user-drag:none;`;
            if (item.rad) css += `border-radius:${item.rad[0]}px ${item.rad[1]}px ${item.rad[2]}px ${item.rad[3]}px;`;
            if (item.n) css += 'image-rendering:pixelated;';
            if (item.o !== undefined) css += `opacity:${item.o};`;
            if (entry.img.style.cssText !== css) entry.img.style.cssText = css;
        }
        for (const [id, entry] of webImageNodes) {
            if (!seen.has(id)) {
                (entry.clips[0] ?? entry.img).remove();
                webImageNodes.delete(id);
            }
        }
    }

    // Optional browser file picker bridge (#2635), feature-detected via `wasm.rune_web_file_dialog`.
    let cancelFilePicker = null;
    function syncFileDialog() {
        if (typeof wasm.rune_web_file_dialog !== 'function') return;
        const size = wasm.rune_web_file_dialog();
        if (!size) return;
        const payload = JSON.parse(decoder.decode(new Uint8Array(wasm.memory.buffer, wasm.rune_web_buffer(0), size)));
        // The host drains every queued request as one JSON array; a newer request replaces an open picker.
        for (const req of pickerRequests(payload)) {
            openFilePicker(req.id, req.kind, Boolean(req.multiple), req.filters ?? [], req.fileName ?? '', req.title ?? '');
        }
    }
    function openFilePicker(id, kind, multiple, filters, fileName, title = '') {
        cancelFilePicker?.();
        const doc = canvas.ownerDocument;
        const win = doc.defaultView ?? window;
        const sendDeferred = (event, after) => {
            queueMicrotask(() => {
                if (disposed) { after?.(); return; }
                try { send(event); } finally { after?.(); }
            });
        };
        if (kind === 'save') {
            const suggestedName = String(fileName || '').trim() || 'download';
            if (typeof win.showSaveFilePicker === 'function') {
                const opts = { suggestedName };
                const types = formatFsaTypes(filters);
                if (types.length) opts.types = types;
                let cancelled = false;
                const abort = () => {
                    if (cancelled) return;
                    cancelled = true;
                    if (cancelFilePicker === abort) cancelFilePicker = null;
                    if (!disposed) sendDeferred({ kind: 'fileDialog', id, cancel: true });
                };
                cancelFilePicker = abort;
                let promise;
                try { promise = win.showSaveFilePicker(opts); }
                catch (err) {
                    cancelFilePicker = null;
                    sendDeferred({ kind: 'fileDialog', id, error: String(err?.message || err || 'save file picker failed') });
                    return;
                }
                Promise.resolve(promise).then(handle => {
                    if (cancelled || disposed) return;
                    if (cancelFilePicker === abort) cancelFilePicker = null;
                    const offered = offerPickedFiles([{ kind: 'save-fsa', handle, name: handle?.name || suggestedName }]);
                    try { send({ kind: 'fileDialog', id, files: offered }); } finally { settlePickedFiles(offered); }
                }, err => {
                    if (cancelled || disposed) return;
                    if (cancelFilePicker === abort) cancelFilePicker = null;
                    if (err?.name === 'AbortError') send({ kind: 'fileDialog', id, cancel: true });
                    else send({ kind: 'fileDialog', id, error: String(err?.message || err || 'save file picker failed') });
                });
                return;
            }
            const offered = offerPickedFiles([{ kind: 'save-download', name: suggestedName }]);
            sendDeferred({ kind: 'fileDialog', id, files: offered }, () => settlePickedFiles(offered));
            return;
        }
        const input = doc.createElement('input');
        input.type = 'file';
        input.multiple = multiple;
        // `FileDialogOptions.title` labels the hidden input for assistive technology (658d9af5b).
        input.setAttribute('aria-label', pickerAriaLabel(title, multiple));
        const accept = formatPickerAccept(filters);
        if (accept) input.accept = accept;
        input.style.cssText = 'position:fixed;left:-9999px;top:-9999px;width:1px;height:1px;opacity:0;pointer-events:none;';
        doc.body?.append?.(input);
        let settled = false, focusTimer = 0;
        const cleanup = () => {
            if (focusTimer) { clearTimeout(focusTimer); focusTimer = 0; }
            win.removeEventListener('focus', onFocus);
            input.remove();
            if (cancelFilePicker === abort) cancelFilePicker = null;
        };
        const abort = () => {
            if (settled) return;
            settled = true;
            cleanup();
            if (!disposed) sendDeferred({ kind: 'fileDialog', id, cancel: true });
        };
        const finishCancel = () => {
            if (settled) return;
            settled = true;
            cleanup();
            if (!disposed) send({ kind: 'fileDialog', id, cancel: true });
        };
        const onFocus = () => {
            if (settled) return;
            if (focusTimer) clearTimeout(focusTimer);
            focusTimer = setTimeout(() => {
                focusTimer = 0;
                if (!settled && !(input.files?.length)) finishCancel();
            }, 300);
        };
        input.addEventListener('change', () => {
            if (settled) return;
            settled = true;
            const list = [...(input.files ?? [])];
            cleanup();
            if (!list.length) {
                if (!disposed) send({ kind: 'fileDialog', id, cancel: true });
                return;
            }
            const offered = offerPickedFiles(list.map(file => ({ kind: 'read', file, name: file.name ?? '' })));
            try { if (!disposed) send({ kind: 'fileDialog', id, files: offered }); }
            finally { settlePickedFiles(offered); }
        });
        input.addEventListener('cancel', finishCancel);
        win.addEventListener('focus', onFocus);
        cancelFilePicker = abort;
        try {
            input.click();
        } catch (err) {
            settled = true;
            cleanup();
            sendDeferred({ kind: 'fileDialog', id, error: String(err?.message || err || 'failed to open file picker') });
        }
    }

    // Pointer Lock API support (#2212, #2274): plain lock synchronously, upgrade unadjustedMovement in place.
    let pointerLocked = false, pointerLockPending = false, pointerLockSeq = 0;
    let pointerLockHasPromise = false, pointerLockCalling = false, pointerLockSyncError = false;
    let pointerLockUnadjustedFailed = false;
    function upgradeUnadjustedMovement(seq) {
        const doc = canvas.ownerDocument;
        if (disposed || pointerLockUnadjustedFailed || !pointerLocked || pointerLockSeq !== seq) return;
        if (doc.pointerLockElement !== canvas || typeof canvas.requestPointerLock !== 'function') return;
        try {
            const res = canvas.requestPointerLock({ unadjustedMovement: true });
            if (res && typeof res.then === 'function') {
                res.then(() => {}, err => {
                    if (err && err.name === 'NotSupportedError') pointerLockUnadjustedFailed = true;
                });
            } else {
                pointerLockUnadjustedFailed = true;
            }
        } catch (err) {
            if (err && (err.name === 'NotSupportedError' || err.name === 'TypeError')) {
                pointerLockUnadjustedFailed = true;
            }
        }
    }
    function requestPointerLock() {
        if (disposed) return;
        if (typeof canvas.requestPointerLock !== 'function') {
            queueMicrotask(() => { if (!disposed) send({ kind: 'pointerLock', locked: false, refused: true }); });
            return;
        }
        const seq = ++pointerLockSeq;
        pointerLockPending = true;
        pointerLockHasPromise = false;
        const fail = () => {
            if (disposed || pointerLockSeq !== seq) return;
            pointerLockPending = false;
            pointerLockHasPromise = false;
            send({ kind: 'pointerLock', locked: false, refused: true });
        };
        try {
            pointerLockCalling = true;
            pointerLockSyncError = false;
            let res;
            try { res = canvas.requestPointerLock(); }
            finally { pointerLockCalling = false; }
            if (res && typeof res.then === 'function') {
                pointerLockHasPromise = true;
                pointerLockSyncError = false;
                res.then(() => {}, fail);
            } else if (pointerLockSyncError) {
                pointerLockSyncError = false;
                fail();
            }
        } catch {
            fail();
        }
    }
    function exitPointerLock() {
        const doc = canvas.ownerDocument;
        pointerLockSeq++;
        pointerLockPending = false;
        pointerLockHasPromise = false;
        if (doc.pointerLockElement === canvas && typeof doc.exitPointerLock === 'function') {
            try { doc.exitPointerLock(); } catch {}
        }
    }
    function syncPointerLock() {
        syncKeepAwake();
        syncPrint();
        if (typeof wasm.rune_web_pointer_lock !== 'function') return;
        const desired = wasm.rune_web_pointer_lock();
        if (desired > 0 && !pointerLocked && !pointerLockPending) requestPointerLock();
        else if (desired < 0 && (pointerLocked || pointerLockPending)) exitPointerLock();
    }

    // `App.keepAwake` / `Tx.setKeepAwake` hold a Screen Wake Lock while wanted (38695c064):
    // the host answers 1 (acquire), 0 (release) or -1 (unchanged) after each event and frame.
    function syncKeepAwake() {
        if (!wakeLock) return;
        const desired = wasm.rune_web_keep_awake();
        if (desired >= 0) wakeLock.sync(desired > 0);
    }
    // `print` jobs queued by the app run in a hidden iframe (26e7915b1).
    function syncPrint() {
        if (typeof wasm.rune_web_print !== 'function') return;
        const size = wasm.rune_web_print();
        if (!size) return;
        let jobs = [];
        try { jobs = JSON.parse(decoder.decode(new Uint8Array(wasm.memory.buffer, wasm.rune_web_buffer(0), size))); } catch { jobs = []; }
        for (const job of Array.isArray(jobs) ? jobs : [jobs]) printRuneJob(job);
    }

    // Touch long-press confirmation after 2 animation frames + trailing background task (#1822, #1827, #1873).
    let touchHoldConfirm = null;
    let activeTouchId = null;
    function cancelTouchHoldConfirm() {
        if (!touchHoldConfirm) return;
        const pending = touchHoldConfirm;
        touchHoldConfirm = null;
        pending.cancelled = true;
        if (pending.raf && typeof cancelAnimationFrame === 'function') cancelAnimationFrame(pending.raf);
        if (pending.controller) pending.controller.abort();
        if (pending.timer) clearTimeout(pending.timer);
    }
    function scheduleTouchHoldConfirm(attempt) {
        cancelTouchHoldConfirm();
        if (disposed) return;
        const token = { cancelled: false, raf: 0, controller: null, timer: 0 };
        touchHoldConfirm = token;
        let yields = 0;
        const isCancelled = () => token.cancelled || disposed || touchHoldConfirm !== token;
        const run = () => {
            token.controller = null;
            token.timer = 0;
            if (isCancelled()) return;
            if (yields < 2 && navigator.scheduling?.isInputPending?.({ includeContinuous: true })) {
                yields += 1;
                scheduleTask();
                return;
            }
            touchHoldConfirm = null;
            send({ kind: 'touchHoldConfirm', attempt });
        };
        const scheduleTask = () => {
            if (typeof globalThis.scheduler?.postTask === 'function') {
                const controller = typeof AbortController === 'function' ? new AbortController() : null;
                token.controller = controller;
                const opts = controller ? { priority: 'background', signal: controller.signal } : { priority: 'background' };
                Promise.resolve(globalThis.scheduler.postTask(run, opts)).catch(() => {});
            } else {
                token.timer = setTimeout(run, 0);
            }
        };
        if (typeof requestAnimationFrame === 'function') {
            token.raf = requestAnimationFrame(() => {
                token.raf = 0;
                if (isCancelled()) return;
                scheduleTask();
            });
        } else {
            scheduleTask();
        }
    }
    function syncTouchHoldConfirm() {
        if (typeof wasm.rune_web_touch_hold_confirm !== 'function') return;
        const attempt = wasm.rune_web_touch_hold_confirm();
        if (attempt > 0) scheduleTouchHoldConfirm(attempt);
        else if (attempt < 0) cancelTouchHoldConfirm();
    }

    function cancelIdleText() {
        if (idleRequest === null) return;
        if (window.requestIdleCallback) window.cancelIdleCallback(idleRequest);
        else window.clearTimeout(idleRequest);
        idleRequest = null;
    }

    function scheduleIdleText() {
        if (!presented || idleRequest !== null || !wasm.rune_web_idle_text?.(0)) return;
        function prepare() {
            idleRequest = null;
            if (disposed || lost) return;
            if (navigator.scheduling?.isInputPending?.({ includeContinuous: true })) {
                scheduleIdleText();
                return;
            }
            if (wasm.rune_web_idle_text(1)) scheduleIdleText();
        }
        // Browsers without requestIdleCallback yield to the event loop after the frame.
        idleRequest = window.requestIdleCallback ? window.requestIdleCallback(prepare) : window.setTimeout(prepare, 0);
    }

    function readField(event, handled) {
        if (hostFocus && wasm.rune_web_page?.() === 12) {
            const metrics = new Float32Array(wasm.memory.buffer, wasm.rune_web_buffer(0), 3);
            hostFocus.sync(metrics[2], event, handled);
        }
        const size = wasm.rune_web_field();
        if (!size) return;
        const pointer = wasm.rune_web_buffer(0);
        const { field, activate } = JSON.parse(decoder.decode(new Uint8Array(wasm.memory.buffer, pointer, size)));
        const explicit = event && ['pointerdown', 'pointerup', 'key', 'tab_enter', 'accessibility', 'menu', 'native_view_focus', 'canvasBlur', 'fieldBlur'].includes(event.kind);
        fields.sync(field ?? null, activate && (!hostFocus || explicit));
    }

    function readJSON(read) {
        const size = read?.();
        if (!size) return null;
        return JSON.parse(decoder.decode(new Uint8Array(wasm.memory.buffer, wasm.rune_web_buffer(0), size)));
    }
    function syncShares() {
        const batch = readJSON(wasm.rune_web_share);
        if (!batch) return;
        const nav = canvas.ownerDocument?.defaultView?.navigator ?? globalThis.navigator;
        for (const item of batch) {
            presentWebShare(item, nav, event => { if (!disposed) send(event); });
        }
    }
    function syncPopup() {
        if (!popup) return;
        const packet = readJSON(wasm.rune_web_popup);
        if (!packet) return;
        const box = canvas.getBoundingClientRect();
        const sx = canvas.width ? box.width * scale / canvas.width : 1;
        const sy = canvas.height ? box.height * scale / canvas.height : 1;
        popup.show(packet, {x: box.left + packet.x * sx, y: box.top + packet.y * sy, width: packet.minWidth * sx});
    }

    const QUIET_EVENTS = new Set([
        'pageScroll', 'pageScrollX', 'wheel', 'gesture', 'keyup', 'mods',
        'visualViewport', 'fieldBlur', 'pointerMotion', 'pointerLock',
        'touchHold', 'touchHoldConfirm', 'gestureStart', 'clipboardCopyAck', 'fileDialog', 'shareReply', 'visibility'
    ]);
    function send(event) {
        if (failedTerminal && event.kind !== 'gpuFallback') return false;
        if (hostFocus && (event.kind === 'pointerdown' || event.kind === 'accessibility')) hostFocus.remember();
        let eventTime;
        if ('timeStamp' in event && event.perfNowMs == null) {
            const captured = runePageNow();
            eventTime = (captured - started) / 1000;
            event.perfNowMs = runePageNow.rawMilliseconds(captured) ?? globalThis.performance?.now?.();
        }
        const message = encoder.encode(JSON.stringify(event));
        const dispatch = () => {
            const pointer = wasm.rune_web_buffer(message.length);
            new Uint8Array(wasm.memory.buffer, pointer, message.length).set(message);
            return wasm.rune_web_event(message.length, eventTime ?? now()) !== 0;
        };
        let handled = fileTransport ? fileTransport.dispatch(event, dispatch) : dispatch();
        const touch = event.pointerType === 'touch' && wasm.rune_web_touch_activation;
        const activate = !touch || (event.kind === 'pointerup' && touch() !== 0);
        autoscroll?.sync(wasm.rune_web_autoscroll());
        islands?.requestSync();
        // Keep play() and PiP requests in the browser's user-activation turn.
        recorder?.drain();
        video?.drain();
        externalSurfaces?.drain();
        fileTransport?.drain();
        if (handled && event.kind === 'resize') frames.resize();
        else if (handled || !QUIET_EVENTS.has(event.kind)) frames.request();
        readField(event, handled);
        if (nativeViews && (event.kind === 'native_view_focus' || event.kind === 'key' || event.kind === 'tab_enter' || event.kind === 'pointerup')) {
            nativeViews.sync(readJSON(wasm.rune_web_native_views));
        }
        clipboard?.drain();
        syncPopup();
        if (hostFocus && event.kind === 'key') handled = hostFocus.escape(event, handled);
        if (activate && (event.kind === 'pointerdown' || event.kind === 'pointerup')) {
            hostFocus?.activate();
            if (event.kind === 'pointerup' && event.button === 'primary' && !popup?.isOpen?.()) {
                fields.activate(true);
            }
        }
        syncPointerLock();
        if (applyFullScreen) applyFullScreen(wasm.rune_web_fullscreen());
        syncFileDialog();
        syncShares();
        if (drainExternalLinks(wasm, canvas.ownerDocument, encoder, decoder, navigation)) frames.request();
        navigation?.sync();
        syncTouchHoldConfirm();
        touchHandles?.sync(readJSON(wasm.rune_web_touch_handles));
        return handled;
    }

    let measuredLimit;
    let cachedCanvasRect = null;
    function invalidateCanvasRect() { cachedCanvasRect = null; }
    function updateSize(measure = true) {
        if (measure !== false) cachedCanvasRect = null;
        if (!page && !resizeTo) return;
        const dpr = Math.max(0.5, window.devicePixelRatio || 1);
        const limit = gpu?.maxSize ?? 8192;
        // ResizeObserver, display scale and visual viewport changes invalidate the measurement.
        // A scene repaint by itself must not force layout of the accessibility mirror.
        if (measure === false && lastSize && scale === dpr && measuredLimit === limit) return;
        measuredLimit = limit;
        let size;
        if (page) size = page.measure(limit);
        else {
            const rect = resizeTo.getBoundingClientRect();
            const height = layout.hasRequestedHeight && resizeTo !== canvas ? canvas.getBoundingClientRect().height : rect.height;
            size = [rect.width, height, dpr];
        }
        if (!page && wasm.rune_web_poll_hidden) {
            coverage.setSuspended(canvas.isConnected === false || size[0] <= 0 ||
                (!config.fitContentHeight && size[1] <= 0));
        }
        const insets = layout.viewport?.insets;
        if (size[0] <= 0 || size[1] <= 0 || (insets === lastInsets && size.every((n, i) => lastSize?.[i] === n))) return;
        lastSize = size;
        lastInsets = insets;
        scale = dpr;
        if (surfaceFailures) {
            resetSurfaceRetry();
            wasm.rune_web_surface_health?.(3, 0);
            force = true;
            frames.afterPresentation();
            frames.request();
        }
        return send({ kind: 'resize', x: size[0], y: size[1], dy:size[3], scale, insets,
            visual: layout.viewport?.visual, h: layout.viewport?.largeHeight });
    }

    function useAppSize(width, height) {
        // A canvas normally derives its intrinsic CSS size from its backing pixels. Preserve its
        // logical size across DPR changes while letting authored CSS and flex/grid control layout.
        const naturalWidth = canvas.hasAttribute('width') ? canvas.width : width;
        const naturalHeight = canvas.hasAttribute('height') ? canvas.height : height;
        const previous = [canvas.style.contain, canvas.style.containIntrinsicSize];
        const contain = getComputedStyle(canvas).contain;
        if (contain === 'content') canvas.style.contain = 'size layout paint style';
        else if (contain !== 'strict' && !contain.split(' ').includes('size')) {
            const rest = contain.split(' ').filter(v => v !== 'none' && v !== 'inline-size');
            canvas.style.contain = ['size', ...rest].join(' ');
        }
        canvas.style.containIntrinsicSize = naturalWidth + 'px ' + naturalHeight + 'px';
        const applied = [canvas.style.contain, canvas.style.containIntrinsicSize];
        restoreNaturalSize = () => {
            if (canvas.style.contain === applied[0]) canvas.style.contain = previous[0];
            if (canvas.style.containIntrinsicSize === applied[1]) canvas.style.containIntrinsicSize = previous[1];
        };
        resizeTo = canvas;
        observer = new ResizeObserver(updateSize);
        observer.observe(canvas);
    }

    const mirrorSchedule = accessibilitySchedule(() => {
        if (!disposed) syncAccessibility(true);
    });
    function syncAccessibility(due = false) {
        const size = due ? wasm.rune_web_flush_accessibility() : wasm.rune_web_accessibility?.();
        // The canvas accepts keyboard input until the first accessible control mounts.
        if (size === -2 && initialTab === null && canvas.tabIndex < 0) canvas.tabIndex = 0;
        mirrorSchedule.update(size);
        if (size > 0) {
            const bytes = new Uint8Array(wasm.memory.buffer, wasm.rune_web_buffer(0), size);
            accessibility.sync(JSON.parse(decoder.decode(bytes)));
            if (!hostFocus && initialTab === null && canvas.tabIndex !== -1) canvas.tabIndex = -1;
        }
    }

    function syncWindowTitle() {
        if (shared || (!layout.full && !page) || (!page && config.clickThroughEmpty) || !wasm.rune_web_window_title) return;
        const size = wasm.rune_web_window_title();
        if (size >= 0) {
            layout.setTitle(decoder.decode(new Uint8Array(wasm.memory.buffer, wasm.rune_web_buffer(0), size)));
        }
    }

    let firstFit = !page && config.fitContentHeight && wasm.rune_web_window_height;
    function applyWindowHeight() {
        if (!wasm.rune_web_window_height || !layout.setHeight(wasm.rune_web_window_height())) return;
        if (!resizeTo) {
            resizeTo = canvas;
            observer = new ResizeObserver(updateSize);
            observer.observe(canvas);
        }
        updateSize();
        accessibility?.place();
    }

    // Swift can enqueue an image or Lottie from an asynchronous callback with
    // no view change. Drain after Swift yields its buffer, even on a quiet poll.
    function drainDecoders() {
        if (images) {
            let size;
            while ((size = wasm.rune_web_image_next()) > 0) {
                const address = wasm.rune_web_buffer(0);
                const [id, limit, kind] = new Uint32Array(wasm.memory.buffer, address, 3);
                images.start(id, address + 12, size - 12, limit, kind);
            }
        }
        lotties?.drain();
    }

    function drawFrame() {
        // During the first GPU fence the visible canvas is still the CPU's.
        // Its live input stays responsive and a changed frame gets a fresh
        // GPU submission before switching the display.
        const drawingGPU = handover ? null : gpu;
        updateSize(false);
        if (drawingGPU?.ensureSurface) {
            if (wasm.rune_web_poll_hidden && coverage.surfaceCovered) return;
            if (drawingGPU.ensureSurface()) force = true;
        }
        if (firstFit) {
            firstFit = false;
            applyWindowHeight();
        }
        // Align the accessibility mirror and refresh the cached canvas rect before
        // syncAccessibility() mutates the mirror DOM so subsequent wheel/pointer events
        // do not force a synchronous layout pass of the mirror.
        accessibility?.place();
        nativeViews?.place();
        if (!cachedCanvasRect) cachedCanvasRect = canvas.getBoundingClientRect();
        // Explicit CPU capture normally uses the reference renderer. Browser
        // frames stay in JS, so a mount with external sources needs the dirty
        // tile backing and the Canvas 2D draw list used during GPU startup.
        if (backend === 'cpu' && externalSurfaces && wasm.rune_web_cpu_frame && wasm.rune_web_cpu_rect) {
            const external = externalSurfaces.registered || video?.hasVideo === true;
            if (external !== Boolean(transferCPU)) {
                transferCPU = external ? makeCPUFrameTransfer(wasm, transparent) : null;
                force = true;
            }
        }
        const full = force;
        if (wasm.rune_web_outlines) wasm.rune_web_outlines(drawingGPU?.outlineSupport ?? -1);
        // Bit 0 requests a full repaint. Bit 1 allows reference rendering of
        // byte-backed surfaces when no GPU handover is expected.
        const cpuFlags = (full ? 1 : 0) | (backend === 'cpu' ? 2 : 0);
        // Only WASI programs linking RuneDemoRendering have this side stream.
        // Reset it before composing, including clear-only and CPU handover frames.
        wasm.rune_demo_frame?.(drawingGPU?.demo ? 1 : 0);
        const length = withRuneTextSceneBatch(() =>
            drawingGPU ? wasm.rune_web_scene(now(), full ? 1 : 0) :
            transferCPU ? wasm.rune_web_cpu_frame(now(), cpuFlags) : wasm.rune_web_frame(now())
        );
        if (drawingGPU && wasm.rune_web_restore_device_callbacks?.()) restoreGPU(drawingGPU.device);
        force = false;
        if (length < 0) {
            let reason = 'Rune could not render the browser frame';
            if (length < -1) {
                const pointer = wasm.rune_web_buffer(0);
                reason += ': ' + decoder.decode(new Uint8Array(wasm.memory.buffer, pointer, -length - 1));
            }
            if (drawingGPU) wasm.rune_web_scene_result?.(0);
            throw new Error(reason);
        }
        let sized = false, poseFlags = 0;
        if (length > 0) {
            if (handover) handover.changed = true;
            let painted = true;
            const pointer = wasm.rune_web_buffer(0);
            const demo = drawingGPU?.demo ? wasm.rune_demo_frame(2) >>> 0 : 0;
            const memory = wasm.memory.buffer;
            if (drawingGPU) {
                if (autoSize && !restoreNaturalSize && length >= 56) {
                    const dimensions = new Uint32Array(memory, pointer, 3);
                    useAppSize(dimensions[1], dimensions[2]);
                    sized = true;
                }
                // A custom Swift compositor may request multiple ordered UI passes. A suppressed
                // UI produces a clear-only packet which still has to reach the drawing buffer.
                const passes = Math.max(1, wasm.rune_web_ui_passes?.() ?? 1);
                try {
                    for (let pass = 0; pass < passes; ++pass) drawingGPU.draw(memory, pointer, length, pass, demo);
                } catch (error) {
                    wasm.rune_web_scene_result?.(0);
                    throw error;
                }
                captures?.draw(drawingGPU);
                // Older reactors have a void acknowledgement. A projected
                // frame can skip unchanged DOM surfaces and touch cursors.
                poseFlags = wasm.rune_web_scene_result?.(1) ?? 0;
                if (surfaceFailures) {
                    resetSurfaceRetry();
                    wasm.rune_web_surface_health?.(2, 0);
                }
                if (drawingGPU.outlineSupport === 0 && !drawingGPU.outlineWarm &&
                    wasm.rune_web_outlines?.(0)) {
                    // The classic renderer stays live during warm-up. A
                    // completion from a retired device cannot replace it.
                    drawingGPU.prepareOutlines().then(ready => {
                        if (disposed || lost || gpu !== drawingGPU) return;
                        wasm.rune_web_outlines(ready ? 1 : -1);
                        frames.request();
                    });
                }
                drawingGPU.frameRenderer.submitSurfaceTiming?.();
                publishLayers(drawingGPU.frameRenderer, full);
            } else {
                const dimensions = new DataView(memory, pointer, 8);
                const width = dimensions.getUint32(0, true);
                const height = dimensions.getUint32(4, true);
                if (underlay && autoSize && !restoreNaturalSize) { useAppSize(width, height); sized = true; }
                if (canvas.width !== width) canvas.width = width;
                if (canvas.height !== height) canvas.height = height;
                if (underlay) {
                    if (!transferCPU) {
                        if (cpu.canvas.width !== width) cpu.canvas.width = width;
                        if (cpu.canvas.height !== height) cpu.canvas.height = height;
                    }
                    underlay.place();
                }
                const blocked = transferCPU && length >= 16 && new DataView(memory, pointer, 16).getUint32(12, true) !== 0;
                if (transferCPU) {
                    painted = transferCPU(cpu, pointer, length);
                    if (!blocked && externalSurfaces?.drawCanvas(cpu)) painted = true;
                } else {
                    const pixels = new Uint8ClampedArray(memory, pointer + 8, length - 8);
                    cpu.putImageData(new ImageData(pixels, width, height), 0, 0);
                }
                if (cpuFirst && underlay && (painted || blocked)) {
                    firstCPUFrameBlocked = Boolean(blocked);
                    gpuStartup?.frame(firstCPUFrameBlocked);
                }
            }
            if (page && wasm.rune_web_page?.() === 12) {
                const [height, top, focused] = new Float32Array(wasm.memory.buffer, wasm.rune_web_buffer(0), 3);
                page.sync(height, top, focused);
                if (webImagesLayer) webImagesLayer.style.height = Math.ceil(height) + 'px';
                nativeViews?.setHeight(Math.ceil(height));
            }
            if (!(poseFlags & 1)) syncWebImages();
            syncAccessibility();
            if (accessibility && wasm.rune_web_scroll_x) {
                const scrollSize = wasm.rune_web_scroll_x();
                if (scrollSize > 0) {
                    const bytes = new Uint8Array(wasm.memory.buffer, wasm.rune_web_buffer(0), scrollSize);
                    accessibility.syncScrollX(JSON.parse(decoder.decode(bytes)));
                }
            }
            autoscroll?.sync(wasm.rune_web_autoscroll());
            syncClickThrough?.(readJSON(wasm.rune_web_click_through));
            const cursorSize = (poseFlags & 2) ? 0 : wasm.rune_web_cursor?.();
            if (cursorSize) {
                const bytes = new Uint8Array(wasm.memory.buffer, wasm.rune_web_buffer(0), cursorSize);
                cursor.update(JSON.parse(decoder.decode(bytes)));
            }
            if (!presented && painted) {
                presented = true;
                fonts?.presented();
                canvas.dispatchEvent(new CustomEvent('runepresent', {bubbles:true}));
                layout.presented(accessibility?.root);
            }
        }
        syncWindowTitle();
        applyWindowHeight();
        readField();
        if (!(poseFlags & 1)) nativeViews?.sync(readJSON(wasm.rune_web_native_views));
        clipboard?.drain();
        syncPopup();
        syncPointerLock();
        if (applyFullScreen) applyFullScreen(wasm.rune_web_fullscreen());
        syncFileDialog();
        syncShares();
        if (drainExternalLinks(wasm, canvas.ownerDocument, encoder, decoder, navigation)) frames.request();
        navigation?.sync();
        syncTouchHoldConfirm();
        touchHandles?.sync(readJSON(wasm.rune_web_touch_handles));
        drainDecoders();
        math?.drain();
        wasmWorkers?.drain();
        recorder?.drain();
        video?.drain();
        externalSurfaces?.drain();
        fileTransport?.drain();
        // Resizing writes an event into the shared reactor buffer. Read the first packet before
        // requesting its device-resolution replacement.
        if (sized && updateSize()) {
            force = true;
            drawFrame();
        }
    }

    function resetSurfaceRetry() {
        clearTimeout(surfaceRetry);
        surfaceRetry = null;
        surfaceFailures = 0;
        if (!disposed) coverage.setSurfaceBlocked(false);
    }

    function waitForSurface(error) {
        // The Swift host computes backoff and records diagnostics. Older
        // reactors use the same delays here, in milliseconds.
        // Suppress submissions while allowing application wakes, timers
        // and clipboard work to run, including while waiting for resize.
        if (wasm.rune_web_poll_hidden) coverage.setSurfaceBlocked(true);
        else frames.pause();
        force = true;
        ++surfaceFailures;
        let delay;
        if (wasm.rune_web_surface_health) {
            const reason = encoder.encode(error.message);
            const pointer = wasm.rune_web_buffer(reason.length);
            new Uint8Array(wasm.memory.buffer, pointer, reason.length).set(reason);
            delay = wasm.rune_web_surface_health(0, reason.length);
        } else {
            delay = surfaceFailures < 5 ? 50 * 2 ** (surfaceFailures - 1) : 0;
        }
        if (surfaceFailures === 1) console.error('Rune canvas refused configuration:', error);
        if (!delay) {
            console.error('Rune canvas is waiting for a resize after repeated configuration failures:', error);
            return;
        }
        const renderer = gpu;
        surfaceRetry = setTimeout(() => {
            if (disposed || lost || gpu !== renderer) return;
            surfaceRetry = null;
            wasm.rune_web_surface_health?.(1, 0);
            coverage.setSurfaceBlocked(false);
            frames.start();
        }, delay);
    }

    function reportFallback(stage, error, message) {
        const reason = String(error?.message ?? error);
        const prevented = dispatchGpuFallback(canvas, stage, reason);
        if (!disposed) send({ kind: 'gpuFallback', code: stage, error: reason, text: message });
        return prevented;
    }
    function failGPU(stage, error) {
        const reason = String(error?.message ?? error);
        const message = stage === 'init' || error instanceof SurfaceAcquisitionError ? reason :
            'The GPU device was lost (' + reason + '). Reload the page to draw again.';
        restoreNaturalSize?.();
        restoreNaturalSize = null;
        layout.restoreStyles();
        const hidden = canvasHiddenOrDetached(canvas);
        const prevented = reportFallback(stage, error, message);
        const hiddenByHandler = !hidden && canvasHiddenOrDetached(canvas);
        console.error(message);
        if (!prevented && !hiddenByHandler && !disposed && !wasm.rune_web_wants_close?.() &&
            !(page && canvas.ownerDocument.querySelector('[data-rune-static]'))) {
            showGPUError(canvas, message, embedded);
        }
        dispose();
    }
    function giveUp(error, stage = 'device_lost') {
        if (disposed || failedTerminal) return;
        if (terminalLoss) {
            failedTerminal = true;
            lost = false;
            frames.pause();
            clearTimeout(recoveryTimer);
            cancelIdleText();
            cancelTouchHoldConfirm();
            exitPointerLock();
            gpu?.dispose();
            gpu = null;
            reportFallback(stage, error);
            frames.afterPresentation();
        } else if (underlay) {
            reportFallback(stage, error);
        } else {
            failGPU(stage, error);
        }
        canvas.dispatchEvent(new CustomEvent('runerenderererror', { detail: error }));
    }

    function tick() {
        if (disposed || lost) return;
        if (failedTerminal) {
            // The reactor keeps draining AppHandle updates without producing pixels.
            wasm.rune_web_frame?.(now());
            return;
        }
        try {
            if (!shared) video?.poll();
            drawFrame();
            islands?.requestSync();
            scheduleIdleText();
        } catch (error) {
            if (error instanceof SurfaceConfigurationError && gpu && !lost) {
                waitForSurface(error);
                return;
            }
            if (error instanceof SurfaceAcquisitionError && gpu && !lost) {
                resetSurfaceRetry();
                clearTimeout(lossHarnessTimer);
                captures?.lost();
                giveUp(error);
                return;
            }
            dispose();
            throw error;
        }
    }

    let textScaleObserver = null, textScaleProbe = null;
    let disposed = false;
    const stopPanicCleanup = registerRunePanicCleanup(wasm.memory, dispose);
    function dispose() {
        clearTimeout(lossHarnessTimer);
        if (disposed) return;
        disposed = true;
        resetSurfaceRetry();
        stopPanicCleanup();
        listeners.abort();
        frames.dispose();
        islands?.disposeChildren?.();
        navigation?.dispose();
        clearTimeout(recoveryTimer);
        devState?.();
        wakeLock?.dispose();
        cancelFilePicker?.();
        exitPointerLock();
        cancelTouchHoldConfirm();
        restoredBeforeFirstDraw?.resolve();
        if (!shared) {
            images?.dispose();
            externalSurfaces?.dispose();
            disposeRuneSpeech(wasm.memory);
            recorder?.dispose();
            video?.dispose();
            lotties?.dispose();
            math?.dispose();
            wasmWorkers?.dispose();
            fileTransport?.dispose();
            disposeRuneNotifications(wasm.memory);
            disposeRuneHighlights(wasm.memory);
            disposeRuneMermaid(wasm.memory);
        }
        fonts?.dispose();
        stopSpelling?.();
        coverage.dispose();
        cancelIdleText();
        observer?.disconnect();
        textScaleObserver?.disconnect();
        textScaleProbe?.remove();
        restoreNaturalSize?.();
        endHandover();
        captures?.dispose();
        gpu?.dispose();
        underlay?.remove();
        underlay = null;
        transferCPU = null;
        cpu = null;
        cursor?.dispose();
        popup?.dispose();
        fields.dispose();
        mirrorSchedule.cancel();
        webImageNodes.clear();
        webImagesLayer?.remove();
        webImagesLayer = null;
        accessibility?.dispose();
        if (initialTab === null) canvas.removeAttribute('tabindex');
        layout.dispose();
        wasm.rune_demo_frame?.(0);
        wasm.rune_web_dispose?.();
    }

    try {
        const focusDocument = canvas.ownerDocument;
        const focusWindow = focusDocument.defaultView ?? window;
        if (wasm.rune_web_page_effects) {
            navigation = mountRuneNavigation(focusWindow, event => {
                if (disposed) return;
                // The WASI buffer is shared with scene packets. Consume the event synchronously
                // outside a frame, then let the frame clock handle any resulting paint.
                const payload = encoder.encode(JSON.stringify(event));
                const address = wasm.rune_web_buffer(payload.length);
                new Uint8Array(wasm.memory.buffer, address, payload.length).set(payload);
                if (wasm.rune_web_event(payload.length, now())) {
                    frames.request();
                    islands?.requestSync();
                }
            }, () => {
                const effects = readJSON(wasm.rune_web_page_effects);
                if (effects?.panic) dispatchPanic(canvas, effects.panic.message, null, effects.panic.phase);
                if (effects?.panicked === false) canvas.removeAttribute('data-rune-panicked');
                return effects;
            });
        }
        const fontsReady = runeTextFontsReady(wasm.memory);
        // Watch DPR with -webkit-device-pixel-ratio fallback for Safari (#2609).
        function watchDisplayScale() {
            const dpr = focusWindow.devicePixelRatio || 1;
            let query = matchMedia('(resolution: ' + dpr + 'dppx)');
            if (!query.matches) {
                const webkit = matchMedia('(-webkit-device-pixel-ratio: ' + dpr + ')');
                if (webkit.matches) query = webkit;
            }
            query.addEventListener('change', () => { updateSize(); watchDisplayScale(); },
                { ...options, once: true });
        }
        watchDisplayScale();
        syncWindowTitle();
        layout.viewport?.watch(updateSize, options, (visual, h) => {
            fields.onVisualViewport?.(visual);
            if (visual) {
                send({ kind: 'visualViewport', x: visual[0], y: visual[1], dy: visual[2], scale: visual[3], h });
            } else {
                send({ kind: 'visualViewport', h });
            }
        });
        if (wasm.rune_web_scene || autoscroll) {
            const media = {
                dark: matchMedia('(prefers-color-scheme: dark)'),
                reducedMotion: matchMedia('(prefers-reduced-motion: reduce)'),
                reducedTransparency: matchMedia('(prefers-reduced-transparency: reduce)'),
                contrastMore: matchMedia('(prefers-contrast: more)'),
                forcedColors: matchMedia('(forced-colors: active)'),
                hover: matchMedia('(hover: hover)'),
                coarse: matchMedia('(pointer: coarse)')
            };
            const readTextScale = () => {
                const root = focusDocument.documentElement;
                const px = root ? parseFloat(focusWindow.getComputedStyle(root).fontSize) : NaN;
                return Number.isFinite(px) && px > 0 ? px / 16 : 1;
            };
            let lastTextScale = readTextScale();
            textScaleProbe = focusDocument.createElement('div');
            textScaleProbe.style.cssText = 'position:fixed;top:0;left:0;width:10rem;height:0;visibility:hidden;pointer-events:none';
            focusDocument.body?.append(textScaleProbe);
            const update = () => {
                lastTextScale = readTextScale();
                send({
                    kind: 'preferences',
                    liveTouchContextMenu: supportsLiveTouchContextMenu(focusWindow.navigator),
                    platformHint: navigatorPlatformHint(focusWindow.navigator),
                    dark: media.dark.matches,
                    reducedMotion: media.reducedMotion.matches,
                    reducedTransparency: media.reducedTransparency.matches,
                    contrast: media.contrastMore.matches || media.forcedColors.matches,
                    hover: media.hover.matches,
                    coarse: media.coarse.matches,
                    systemTextScale: lastTextScale,
                    languages: preferredLanguages(focusWindow.navigator),
                    hourCycle: preferredHourCycle(focusWindow.Intl)
                });
            };
            textScaleObserver = new ResizeObserver(() => {
                const next = readTextScale();
                if (next !== lastTextScale) update();
            });
            if (textScaleProbe.isConnected) textScaleObserver.observe(textScaleProbe, { box: 'border-box' });
            for (const query of Object.values(media)) query.addEventListener('change', update, options);
            focusWindow.addEventListener('languagechange', update, options);
            update();
        }
        if (page) {
            const scroll = () => send({kind:'pageScroll', y:page.scrollY()});
            window.addEventListener('scroll', scroll, {...options, passive:true});
            window.addEventListener('resize', updateSize, options);
            updateSize();
            scroll();
        }
        canvas.addEventListener('keydown', event => {
            if (page && !page.focused && ['ArrowUp','ArrowDown','PageUp','PageDown','Home','End',' '].includes(event.key)) return;
            if (clipboard && fields.appImeActive() && isPasteChord(event)) return;
            if (clipboard && (event.ctrlKey || event.metaKey) && !event.altKey && !event.getModifierState?.('AltGraph') &&
                ['c', 'x', 'v'].includes(event.key.toLowerCase())) return;
            if (event.isComposing) return;
            const handled = send(keyEvent(event));
            if (handled || !browserShortcut(event, false)) {
                if (handled) event.preventDefault();
            }
        }, options);
        canvas.addEventListener('keyup', event => {
            if (!event.isComposing && send({ ...keyEvent(event), kind: 'keyup' })) event.preventDefault();
        }, options);
        // Prevent default on primary canvas mousedown so iOS taps keep hidden text field focus (#1441).
        canvas.addEventListener('mousedown', event => {
            if (event.button === 0) event.preventDefault();
        }, { ...options, capture: true });
        // Pointer Lock lifecycle listeners (#2212, #2274).
        focusDocument.addEventListener('pointerlockchange', () => {
            if (disposed) return;
            const locked = focusDocument.pointerLockElement === canvas;
            if (locked) {
                if (pointerLocked) return;
                if (!pointerLockPending) {
                    if (typeof focusDocument.exitPointerLock === 'function') {
                        try { focusDocument.exitPointerLock(); } catch {}
                    }
                    return;
                }
                pointerLocked = true;
                pointerLockPending = false;
                pointerLockHasPromise = false;
                const seq = pointerLockSeq;
                send({ kind: 'pointerLock', locked: true });
                upgradeUnadjustedMovement(seq);
            } else if (pointerLocked) {
                pointerLocked = false;
                pointerLockPending = false;
                pointerLockHasPromise = false;
                send({ kind: 'pointerLock', locked: false });
            }
        }, options);
        focusDocument.addEventListener('pointerlockerror', () => {
            if (disposed || pointerLockHasPromise || !pointerLockPending) return;
            if (pointerLockCalling) { pointerLockSyncError = true; return; }
            pointerLockPending = false;
            send({ kind: 'pointerLock', locked: false, refused: true });
        }, options);
        focusDocument.addEventListener('pointermove', event => {
            if (!pointerLocked || focusDocument.pointerLockElement !== canvas) return;
            if (event.pointerType && event.pointerType !== 'mouse') return;
            const dx = typeof event.movementX === 'number' ? event.movementX : 0;
            const dy = typeof event.movementY === 'number' ? event.movementY : 0;
            if (dx === 0 && dy === 0) return;
            send({ kind: 'pointerMotion', dx, dy });
        }, { ...options, capture: true, passive: true });
        // The canvas, text mirror, and page controls share one browser window.
        const syncWindowFocus = event => {
            const focused = !focusDocument.hidden && focusDocument.hasFocus();
            if (!send({ kind: 'focus', focused }) && (event?.type === 'blur' || focusDocument.hidden) && !focused) {
                send({ kind: 'focuslost' }); // Older reactors only accept the keyboard reset.
            }
        };
        focusWindow.addEventListener('focus', syncWindowFocus, options);
        focusWindow.addEventListener('blur', event => {
            activeTouchId = null;
            cancelTouchHoldConfirm();
            syncWindowFocus(event);
        }, options);
        let clockSample = sampleWallClock();
        // Visibility change wakes poll and reports window visibility (#1308).
        focusDocument.addEventListener('visibilitychange', () => {
            const visible = !focusDocument.hidden;
            const focused = visible && focusDocument.hasFocus();
            if (!visible) {
                activeTouchId = null;
                cancelTouchHoldConfirm();
            }
            const sample = sampleWallClock();
            const change = visible && clockChange(clockSample, sample);
            clockSample = sample;
            if (change) {
                send({kind:'clock_change', change});
                if (disposed) return;
            }
            coverage.setHidden(!visible);
            send({ kind: 'visibility', visible, focused });
            if (!visible) syncWindowFocus({ type: 'visibilitychange' });
        }, options);
        if (focusDocument.hidden) send({ kind: 'visibility', visible: false, focused: false });
        queueMicrotask(() => { if (!disposed) syncWindowFocus(); });
        focusWindow.addEventListener('resize', invalidateCanvasRect, options);
        focusWindow.addEventListener('scroll', invalidateCanvasRect, { ...options, capture: true, passive: true });
        // Browser contextmenu on touch hold (#1827).
        focusDocument.addEventListener('contextmenu', event => {
            const touchOrigin = event.target === canvas
                && activeTouchId !== null
                && event.button !== 2
                && (event.pointerType === 'touch' || event.pointerType === undefined || event.pointerType === '');
            if (touchOrigin) {
                event.preventDefault();
                const pid = typeof event.pointerId === 'number' && event.pointerId > 0 ? event.pointerId : activeTouchId;
                send({ kind: 'touchHold', pointerId: pid });
            }
        }, { ...options, capture: true });
        if (!popup) canvas.addEventListener('contextmenu', event => event.preventDefault(), options);
        function localPoint(event) {
            const rect = cachedCanvasRect ?? (cachedCanvasRect = canvas.getBoundingClientRect());
            if (!rect.width || !rect.height) return null;
            return { x: (event.clientX - rect.left) * canvas.width / (rect.width * scale),
                     y: (event.clientY - rect.top) * canvas.height / (rect.height * scale) };
        }
        if (!page && config.clickThroughEmpty && wasm.rune_web_click_through) {
            syncClickThrough = mountClickThrough(canvas, accessibility?.root, listeners.signal,
                localPoint, () => send({ kind: 'leave' }), () => autoscroll?.active);
        }
        const gestures = !page && !config.fitContentHeight
            ? mountWebKitGestures(canvas, listeners.signal,
                node => node === canvas || touchHandles?.contains(node)
                    || (node?.nodeType && accessibility?.root?.contains(node)), localPoint, send)
            : null;
        // Wheel events: ease Firefox line-notches, handle DOM_DELTA_PAGE, preserve unclaimed pinch-zoom (#2609).
        canvas.addEventListener('wheel', event => {
            if (gestures?.forwarding && event.ctrlKey && !event.altKey) {
                event.preventDefault();
                return;
            }
            const point = localPoint(event);
            if (!point) return;
            const handled = send({ kind: 'wheel', ...point, dx: event.deltaX, dy: event.deltaY,
                // Keep the actual browser zoom even when the backing surface is clamped.
                scale: focusWindow.devicePixelRatio, deltaMode: event.deltaMode,
                ...wheelMetadata(event), timeStamp: event.timeStamp,
                shift: event.shiftKey, ctrl: event.ctrlKey,
                alt: event.altKey, cmd: event.metaKey, isMac: IS_MAC, isFirefox: IS_FIREFOX });
            if (handled) event.preventDefault();
        }, { ...options, passive: false });
        // Forward wheel, touch, and primary drags over armed external links in the a11y mirror (#2181).
        if (!page && accessibility?.root) {
            const a11y = accessibility.root;
            let forwarding = false, a11yTouchId = null, pendingLinkDrag = null, suppressLinkClickUntil = 0;
            let dismissedPointer = null;
            clearLinkDrag = () => { pendingLinkDrag = null; dismissedPointer = null; };
            focusWindow.addEventListener('blur', clearLinkDrag, options);
            focusDocument.addEventListener('visibilitychange', () => { if (focusDocument.hidden) clearLinkDrag(); }, options);
            const forwardPointer = (type, src) => {
                forwarding = true;
                try { forwardCanvasPointer(canvas, type, src); } finally { forwarding = false; }
            };
            a11y.addEventListener('wheel', event => {
                if (forwarding) return;
                const init = {
                    deltaX: event.deltaX ?? 0, deltaY: event.deltaY ?? 0, deltaZ: event.deltaZ ?? 0,
                    deltaMode: event.deltaMode ?? 0, clientX: event.clientX ?? 0, clientY: event.clientY ?? 0,
                    shiftKey: !!event.shiftKey, ctrlKey: !!event.ctrlKey, altKey: !!event.altKey, metaKey: !!event.metaKey,
                    bubbles: false, cancelable: true
                };
                const forwarded = typeof WheelEvent === 'function' ? new WheelEvent('wheel', init) : Object.assign({ type: 'wheel', defaultPrevented: false, preventDefault() { this.defaultPrevented = true; } }, init);
                rememberWheelSource(forwarded, event);
                forwarding = true;
                let ok;
                try { ok = canvas.dispatchEvent(forwarded); } finally { forwarding = false; }
                if (ok === false || forwarded.defaultPrevented) event.preventDefault();
            }, { ...options, passive: false });
            a11y.addEventListener('dragstart', event => event.preventDefault(), options);
            a11y.addEventListener('click', event => {
                if (suppressLinkClickUntil > performance.now()) {
                    suppressLinkClickUntil = 0;
                    event.preventDefault();
                    event.stopImmediatePropagation();
                }
            }, { ...options, capture: true });
            a11y.addEventListener('pointerdown', event => {
                if (forwarding || !autoscroll?.active || event.pointerType === 'touch') return;
                // A press over a mirrored element dismisses the scroll gesture.
                // Forward its matching release even if it lands outside the canvas.
                event.preventDefault();
                event.stopImmediatePropagation();
                pendingLinkDrag = null;
                dismissedPointer = event.pointerId ?? 1;
                suppressLinkClickUntil = performance.now() + 500;
                forwardPointer('pointerdown', event);
            }, { ...options, capture: true });
            a11y.addEventListener('pointerdown', event => {
                if (forwarding) return;
                if (event.pointerType === 'touch') {
                    a11yTouchId = event.pointerId;
                    if (!config.fitContentHeight) event.preventDefault();
                    forwardPointer('pointerdown', event);
                } else if (event.button === 0 && !event.ctrlKey && !event.metaKey && !event.shiftKey && !event.altKey) {
                    suppressLinkClickUntil = 0;
                    pendingLinkDrag = { pointerId: event.pointerId, startX: event.clientX, startY: event.clientY, down: event, active: false };
                }
            }, options);
            a11y.addEventListener('pointermove', event => {
                if (!forwarding && event.pointerType === 'touch' && a11yTouchId === event.pointerId) {
                    forwardPointer('pointermove', event);
                }
            }, { ...options, passive: true });
            for (const endType of ['pointerup', 'pointercancel']) {
                a11y.addEventListener(endType, event => {
                    if (!forwarding && event.pointerType === 'touch' && a11yTouchId === event.pointerId) {
                        a11yTouchId = null;
                        forwardPointer(endType, event);
                    }
                }, options);
            }
            focusWindow.addEventListener('pointermove', event => {
                if (forwarding || !pendingLinkDrag || event.pointerId !== pendingLinkDrag.pointerId) return;
                if (!pendingLinkDrag.active) {
                    if (Math.hypot(event.clientX - pendingLinkDrag.startX, event.clientY - pendingLinkDrag.startY) <= 4) return;
                    pendingLinkDrag.active = true;
                    suppressLinkClickUntil = performance.now() + 500;
                    forwardPointer('pointerdown', pendingLinkDrag.down);
                    if (event.target !== canvas) forwardPointer('pointermove', event);
                } else if (event.target !== canvas) {
                    forwardPointer('pointermove', event);
                }
            }, { ...options, capture: true, passive: true });
            for (const endType of ['pointerup', 'pointercancel']) {
                focusWindow.addEventListener(endType, event => {
                    if (forwarding) return;
                    if (dismissedPointer !== null && dismissedPointer === (event.pointerId ?? 1)) {
                        dismissedPointer = null;
                        if (event.target !== canvas) forwardPointer(endType, event);
                        return;
                    }
                    if (!pendingLinkDrag || event.pointerId !== pendingLinkDrag.pointerId) return;
                    const drag = pendingLinkDrag;
                    pendingLinkDrag = null;
                    if (!drag.active) return;
                    suppressLinkClickUntil = performance.now() + 500;
                    if (event.target !== canvas) forwardPointer(endType, event);
                }, { ...options, capture: true, passive: true });
            }
        }
        const buttons = ['primary', 'middle', 'secondary', 'back', 'forward'];
        for (const kind of ['pointerdown', 'pointermove', 'pointerup', 'pointercancel']) {
            canvas.addEventListener(kind, event => {
                if (kind === 'pointerdown') cachedCanvasRect = null;
                if (event.pointerType === 'touch') {
                    if (kind === 'pointerdown' && activeTouchId === null) activeTouchId = event.pointerId;
                    else if ((kind === 'pointerup' || kind === 'pointercancel') && event.pointerId === activeTouchId) {
                        activeTouchId = null;
                        cancelTouchHoldConfirm();
                    }
                }
                const point = localPoint(event);
                if (!point) return;
                const isSecondary = event.button === 2 || (IS_MAC && event.button === 0 && event.ctrlKey && !event.metaKey);
                const secondary = isSecondary && popup && event.pointerType !== 'touch';
                const dismissing = autoscroll?.active && event.pointerType !== 'touch';
                if (kind === 'pointerdown' && !secondary && !popup?.isOpen?.() && !dismissing) {
                    if (!hostFocus && !(event.pointerType === 'touch' && wasm.rune_web_touch_activation)) {
                        canvas.focus({ preventScroll: true });
                    }
                    try { canvas.setPointerCapture(event.pointerId); } catch {}
                }
                const samples = pointerSamples(kind, event);
                for (const sample of samples) {
                    const coordinates = sample === event || !Number.isFinite(sample.clientX) || !Number.isFinite(sample.clientY)
                        ? point : localPoint(sample);
                    if (!coordinates) continue;
                    send({ kind, ...coordinates, button: buttons[event.button] ?? (event.button >= 0 ? 'other:' + event.button : undefined), pointerType: event.pointerType, pointerId: event.pointerId,
                        telemetry: packPointerTelemetry(sample, event),
                        shift: event.shiftKey, ctrl: event.ctrlKey, alt: event.altKey, cmd: event.metaKey, isMac: IS_MAC,
                        timeStamp: sample.timeStamp ?? event.timeStamp });
                }
                if (kind === 'pointerdown' && secondary && !dismissing) {
                    const claim = readJSON(wasm.rune_web_secondary_claim) ?? {kind:''};
                    if (popup.arm(event, claim)) {
                        try { canvas.setPointerCapture(event.pointerId); } catch {}
                        event.preventDefault();
                    }
                } else if (kind === 'pointerdown' && (!page || event.pointerType !== 'touch')) event.preventDefault();
            }, options);
        }
        canvas.addEventListener('lostpointercapture', event => {
            if (event.pointerType !== 'touch') {
                send({ kind: 'pointercancel', pointerType: event.pointerType, pointerId: event.pointerId, lostCapture: true });
            }
        }, options);
        if (page || resizeTo) {
            observer = new ResizeObserver(updateSize);
            observer.observe(page?.container ?? resizeTo);
        }
        function startCPU() {
            if (!underlay) underlay = mountCPUUnderlay(canvas, transparent);
            if (!underlay) return false;
            cpu = underlay.context;
            transferCPU = wasm.rune_web_cpu_frame && wasm.rune_web_cpu_rect ? makeCPUFrameTransfer(wasm, transparent) : null;
            wasm.rune_web_reset_renderer?.();
            force = true;
            frames.pause();
            lost = false;
            try {
                drawFrame();
                scheduleIdleText();
                frames.afterPresentation();
                return true;
            } catch (error) {
                underlay.remove();
                underlay = null;
                transferCPU = null;
                cpu = null;
                if (startPolicy === 'only') throw error;
                console.warn('Rune could not present its CPU frame:', error);
                return false;
            }
        }
        async function presentGPU(renderer) {
            if (disposed || !renderer) { renderer?.dispose(); return; }
            if (startPolicy === 'auto' && cpuFirst && automatic && underlay && renderer.gl && isSoftwareRenderer(renderer.info)) {
                renderer.dispose();
                throw Error('WebGL software fallback adapter rejected under CpuFirst::Auto');
            }
            lost = false;
            if (wasm.rune_web_gpu_ready) {
                // Each device may have a different fixed-scale glyph policy.
                const {api, renderer: name, vendor, version, software} = renderer.info;
                const info = encoder.encode(JSON.stringify({api, renderer: name, vendor, version, software}));
                const pointer = wasm.rune_web_buffer(info.length);
                new Uint8Array(wasm.memory.buffer, pointer, info.length).set(info);
                wasm.rune_web_gpu_ready(renderer.gl ? 1 : 0, info.length);
            }
            frames.pause();
            gpu = renderer;
            // Visibility can change while the shared device or fonts load.
            if (wasm.rune_web_poll_hidden && coverage.surfaceCovered) renderer.releaseSurface?.();
            renderer.onElementShaderSettled = (key, status) => {
                if (disposed || gpu !== renderer) return;
                if (key && status) {
                    const [low, high] = key.split('/').map(Number);
                    wasm.rune_web_shader_status?.(low, high, status);
                }
                // Unchanged scenes can still need the first shaded draw. A
                // completion during handover must survive a CPU-only tick.
                if (handover) handover.changed = true;
                else {
                    force = true;
                    frames.request();
                }
            };
            force = true;
            if (underlay) {
                // Keep the last CPU image visible until the new device finished its first submission.
                try {
                    drawFrame();
                    readHandoverDrift(renderer, cpu, canvas.width, canvas.height).catch(error => {
                        console.warn('Rune could not read back the first GPU frame:', error);
                    });
                    const pending = handover = {barrier: new AbortController(), changed: false};
                    const done = finishGPUFrame(renderer, pending.barrier.signal);
                    frames.afterPresentation();
                    await done;
                    if (disposed || pending !== handover || gpu !== renderer) return;
                    endHandover();
                    frames.pause();
                    if (pending.changed) {
                        force = true;
                        drawFrame();
                    }
                } catch (error) {
                    if (disposed || gpu !== renderer) return;
                    endHandover();
                    gpu = null;
                    renderer.dispose();
                    // Keep the interactive CPU surface when a device fails its first real frame.
                    wasm.rune_web_reset_renderer?.();
                    force = true;
                    frames.start();
                    throw error;
                }
                if (disposed || gpu !== renderer) return;
                underlay.remove();
                underlay = null;
                transferCPU = null;
                cpu = null;
                // Match the WebGPU loss harness after the first fenced frame
                // becomes visible. A failed frame or WebGL fallback never arms it.
                const delay = globalThis.RUNE_LOSE_GPU_AFTER;
                if (!renderer.gl && Number.isFinite(delay)) {
                    lossHarnessTimer = setTimeout(() => onLost(renderer, 'RUNE_LOSE_GPU_AFTER'),
                        Math.min(0x7fffffff, Math.max(0, Math.trunc(delay))));
                }
            }
            frames.start();
        }
        async function activateWebGL(waitQuiet = false) {
            // Install both listeners before the first await. A host may lose
            // its context on the same turn as mount, even during import.
            let glLost = false, generation = 0, loaded = false;
            canvas.addEventListener('webglcontextlost', event => {
                ++generation;
                captures?.lost();
                if (terminalLoss) {
                    giveUp(new Error('Rune WebGL context lost'));
                    restoredBeforeFirstDraw?.resolve();
                    restoredBeforeFirstDraw = null;
                    return;
                }
                event.preventDefault();
                endHandover();
                glLost = lost = true;
                gpu?.frameRenderer.cancelTimings?.();
                gpu = null; // The browser discards every object associated with the lost context.
                wasm.rune_web_gpu_lost?.();
                frames.pause();
                cancelIdleText();
                // A full-window WebGL app can keep drawing during restore
                // even when it skipped CPU startup or chose WebGL explicitly.
                if (!embedded && !page && wasm.rune_web_frame && !startCPU()) lost = true;
            }, options);
            canvas.addEventListener('webglcontextrestored', () => {
                if (disposed || failedTerminal) return;
                glLost = lost = false;
                force = true;
                if (loaded) resume();
            }, options);

            const { loadRuneShaders, RuneWebGL } = await import('./rune-webgl.mjs');
            if (disposed || failedTerminal) return;
            const [shaders] = await Promise.all([loadRuneShaders(shaderDirectory), fontsReady]);
            if (waitQuiet) await waitForQuiet({ signal: listeners.signal });
            if (disposed || failedTerminal) return;
            sources = shaders;
            loaded = true;
            return new Promise((resolve, reject) => {
                restoredBeforeFirstDraw = { resolve, reject };
                if (!glLost) resume();
            });

            async function resume() {
                const version = ++generation;
                const stale = () => disposed || failedTerminal || generation !== version;
                try {
                    const renderer = await RuneWebGL.create(canvas, sources, {
                        drawEffect, surfaceTiming, transparent, isAborted: stale
                    });
                    if (stale() || !renderer) { renderer?.dispose(); return; }
                    // Allow a CPU underlay to paint before constructing the GPU frame.
                    if (underlay) await new Promise(resolve => setTimeout(resolve, 0));
                    if (stale() || renderer.gl.isContextLost()) { renderer.dispose(); return; }
                    await presentGPU(renderer);
                    if (stale() || renderer.gl.isContextLost()) return;
                    restoredBeforeFirstDraw?.resolve();
                    restoredBeforeFirstDraw = null;
                } catch (error) {
                    // A link can observe loss before the browser delivers the
                    // event. The next restoration owns the first-draw promise.
                    if (stale() || canvas.getContext('webgl2')?.isContextLost()) return;
                    const pending = restoredBeforeFirstDraw;
                    restoredBeforeFirstDraw = null;
                    if (pending) pending.reject(error);
                    else giveUp(error);
                }
            }
        }
        async function activateWebGPU() {
            const { RuneWebGPU } = await import('./rune-webgpu.mjs');
            const createDemo = wasm.rune_demo_frame && (await import('./rune-webgpu-demo.mjs')).createDemo;
            if (disposed) return;
            wasm.rune_demo_frame?.(0);
            if (wasm.rune_web_poll_hidden && !page && resizeTo) {
                const box = resizeTo.getBoundingClientRect();
                coverage.setSuspended(canvas.isConnected === false || box.width <= 0 ||
                    (!config.fitContentHeight && box.height <= 0));
            }
            const create = () => RuneWebGPU.create(canvas, {
                surfaceCovered: () => Boolean(wasm.rune_web_poll_hidden && coverage.surfaceCovered),
                createDemo, drawGPUEffect, surfaceTiming, onLost, transparent, terminalLoss, page: gpuPage,
                powerPreference: config.gpuPowerPreference,
                deviceLimits: wasm.rune_web_gpu_limits && (limits => {
                    const message = encoder.encode(JSON.stringify(limits));
                    const address = wasm.rune_web_buffer(message.length);
                    new Uint8Array(wasm.memory.buffer, address, message.length).set(message);
                    const size = wasm.rune_web_gpu_limits(message.length);
                    if (!size) return null;
                    const output = wasm.rune_web_buffer(0);
                    return JSON.parse(decoder.decode(new Uint8Array(wasm.memory.buffer, output, size)));
                }),
                rejectSoftware: startPolicy === 'auto' && cpuFirst && automatic && Boolean(underlay)
            });
            let renderer = await create();
            try {
                await fontsReady;
                if (!disposed && renderer.lostReason && !terminalLoss) {
                    // A device may disappear while a first-paint font is loading.
                    renderer.dispose();
                    renderer = await create();
                }
                if (renderer.lostReason) throw Error('Rune GPU device lost: ' + renderer.lostReason);
                return await presentGPU(renderer);
            } catch (error) {
                if (gpu !== renderer) renderer.dispose();
                throw error;
            }
        }
        function scheduleRecovery(error) {
            if (disposed) return;
            const delay = terminalLoss ? null : nextRecoveryDelay(performance.now());
            if (delay === null) return giveUp(error);
            clearTimeout(recoveryTimer);
            recoveryTimer = setTimeout(() => {
                if (disposed || gpu) return;
                activateWebGPU().catch(scheduleRecovery);
            }, delay);
        }
        function onLost(renderer, reason) {
            if (disposed || renderer !== gpu) return;
            resetSurfaceRetry();
            clearTimeout(lossHarnessTimer);
            captures?.lost();
            endHandover();
            const error = new Error('Rune GPU device lost: ' + reason);
            if (terminalLoss) return giveUp(error);
            frames.pause();
            cancelIdleText();
            renderer.dispose();
            gpu = null;
            lost = true;
            wasm.rune_web_gpu_lost?.();
            force = true;
            if (cpuFirst) startCPU();
            scheduleRecovery(error);
        }
        function startGPU() {
            if (backend === 'webgl2') return activateWebGL(cpuFirst);
            return activateWebGPU().catch(error => {
                if (disposed || !automatic || gpu || error instanceof HandoverTimeout) throw error;
                // Wait for quiet before synchronous WebGL2 fallback on a CPU-first page (#1637).
                return activateWebGL(cpuFirst);
            });
        }
        let ready;
        // Inline CPU-only canvases draw in place. Only full windows can
        // temporarily use a second canvas during GPU handover.
        cpuFirst = Boolean(backend !== 'cpu' && !embedded && !terminalLoss && implicitBackend &&
            wasm.rune_web_frame && startPolicy !== 'off');
        if (cpuFirst) {
            ready = Promise.resolve(fontsReady).then(() => {
                if (disposed) return;
                if (!startCPU()) return startGPU();
                if (startPolicy === 'only') return;
                if (wasm.rune_web_gpu_startup) {
                    gpuStartup = startCPUFirstGPU({
                        step: wasm.rune_web_gpu_startup, signal: listeners.signal,
                        webgpu: backend === 'webgpu' ? activateWebGPU : null,
                        webgl: () => activateWebGL(false), allowWebGL: automatic || backend === 'webgl2',
                        canFallback: error => !disposed && !gpu && !(error instanceof HandoverTimeout),
                    });
                    gpuStartup.frame(firstCPUFrameBlocked);
                }
                return (gpuStartup?.ready ?? startGPU()).catch(error => {
                    if (disposed || gpu) throw error;
                    reportFallback(error instanceof HandoverTimeout ? 'handover_timeout' : 'init', error);
                    console.warn('Rune continues drawing on the CPU:', error);
                });
            });
        } else if (backend !== 'cpu') {
            ready = startGPU();
        } else if (fontsReady) {
            ready = fontsReady.then(() => { if (!disposed) frames.start(); });
        } else {
            frames.start();
            ready = Promise.resolve();
        }
        ready = ready.catch(error => {
            if (terminalLoss) return giveUp(error, 'init');
            if (!disposed && backend !== 'cpu' && !cpuFirst) failGPU('init', error);
            else dispose();
            throw error;
        });
        return { dispose, ready, requestRedraw: () => frames.request(),
            nativeViewElement: id => nativeViews?.element(id) ?? null,
            hasNativeViewFocus: () => nativeViews?.focused() ?? false,
            mediaElement: id => video?.mediaElement(id) ?? null, get renderer() { return gpu?.info ?? (cpu ? { api: 'Canvas 2D' } : null); } };
    } catch (error) {
        dispose();
        throw error;
    }
}

/**
 * Connects a lightweight Server-Sent Events (`/__rune_hot`) listener for `rune-hot web`
 * live reload in the browser, calling `onReload(payload)` (or reloading the page by default).
 */
export function connectRuneHotReload({ url = '/__rune_hot', onReload = null } = {}) {
    if (typeof EventSource === 'undefined') return { close() {} };
    const source = new EventSource(url);
    source.addEventListener('reload', event => {
        let payload = { generation: 0, files: [] };
        try {
            payload = JSON.parse(event.data);
        } catch {}
        if (typeof onReload === 'function') {
            onReload(payload);
        } else if (typeof globalThis.location?.reload === 'function') {
            try { globalThis.__runeDevSave?.(); } catch {}
            globalThis.location.reload();
        }
    });
    return {
        close() { source.close(); }
    };
}
