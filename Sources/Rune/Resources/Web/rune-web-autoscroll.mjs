import { isPasteChord } from './rune-web-keys.mjs';

// The WASI runtime is shared across desktop, mobile and embedded browsers.
// Keep platform policy in Swift. Escape the field separator in browser hints.
export function navigatorPlatformHint(nav = globalThis.navigator) {
    const clean = value => typeof value === 'string' ? value.replace(/\x1f/g, ' ') : '';
    return [clean(nav?.userAgentData?.platform), clean(nav?.platform), clean(nav?.userAgent),
        nav?.userAgentData?.mobile === true ? '1' : '0'].join('\x1f');
}

// Rune owns the scroll gesture. The browser can still deliver a Linux PRIMARY
// paste or a link click in the same task as the up event which ended the gesture.
export function mountRuneAutoscroll(canvas, mirror, fields, signal, { key, disarm, changed }) {
    const doc = canvas.ownerDocument, win = doc.defaultView;
    let active = false, middleDown = false, suppression = null;
    const capture = { capture: true, signal };
    const field = target => fields.ownsEditor(target);
    const owns = target => target === canvas || field(target) || mirror?.contains(target);
    const clear = () => {
        if (suppression !== null) win.clearTimeout(suppression);
        suppression = null;
    };
    const suppress = () => {
        clear();
        suppression = win.setTimeout(() => { suppression = null; }, 0);
    };
    const reset = () => {
        active = false;
        middleDown = false;
        clear();
    };
    win.addEventListener('blur', reset, { signal });
    doc.addEventListener('visibilitychange', () => { if (doc.hidden) reset(); }, { signal });
    signal.addEventListener('abort', reset, { once: true });
    win.addEventListener('pointerdown', event => {
        if (event.button !== 1 || !owns(event.target)) return;
        if (active) middleDown = true;
        if (field(event.target)) {
            event.preventDefault();
            if (active) suppress();
        }
    }, capture);
    for (const type of ['pointerup', 'pointercancel']) {
        win.addEventListener(type, event => {
            if (event.button === 1 && (middleDown || active)) {
                middleDown = false;
                suppress();
            }
        }, capture);
    }
    for (const type of ['mousedown', 'auxclick']) {
        win.addEventListener(type, event => {
            if (event.target === canvas || field(event.target)) {
                if (event.button === 1) event.preventDefault();
            } else if (mirror?.contains(event.target) &&
                (active || (event.button === 1 && suppression !== null))) {
                event.preventDefault();
            }
        }, capture);
    }
    for (const type of ['paste', 'beforeinput']) {
        win.addEventListener(type, event => {
            if (!(active || suppression !== null) || !owns(event.target)) return;
            if (type === 'beforeinput' && !['insertFromPaste', 'insertFromPasteAsQuotation'].includes(event.inputType)) return;
            event.preventDefault();
            event.stopImmediatePropagation();
        }, capture);
    }
    win.addEventListener('keydown', event => {
        if ((!active && suppression === null) || !owns(event.composedPath?.()[0] ?? event.target)
            || event.isComposing || fields.isComposing() || event.keyCode === 229 ||
            ['Control', 'Shift', 'Alt', 'Meta', 'AltGraph'].includes(event.key)) return;
        if (!active) {
            if (isPasteChord(event)) clear();
            return;
        }
        event.preventDefault();
        event.stopImmediatePropagation();
        key(event, field(event.target));
    }, capture);
    return {
        get active() { return active; },
        get suppressPaste() { return active || suppression !== null; },
        sync(value) {
            const next = Boolean(value);
            if (signal.aborted || active === next) return;
            active = next;
            if (active) {
                clear();
                disarm();
            } else {
                suppress();
            }
            changed();
        }
    };
}
