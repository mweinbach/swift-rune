import { rememberWheelSource } from './rune-web-pointer.mjs';

// Adapted from anomalyco/rune platform/web/bridge.js (MIT, Copyright 2026 Anomaly).
// This module keeps each reactor's DOM nodes in its own registry. Islands
// sharing a reactor have separate hosts and focus queues.

function ownsBridgeTarget(h, target) {
    return target === h.canvas || h.fields.ownsEditor(target) || h.a11y?.contains(target)
        || isNativeViewTarget(h, target) || h.menuOpen();
}

function syncEmbeddedMirrorBox(h) {
    if (!h.embedded || h.page || !h.canvas.parentElement) return;
    const w = h.canvas.offsetWidth;
    const ht = h.canvas.offsetHeight;
    if (typeof w !== 'number' || typeof ht !== 'number' || w <= 0 || ht <= 0) return;
    const left = typeof h.canvas.offsetLeft === 'number' ? h.canvas.offsetLeft : 0;
    const top = typeof h.canvas.offsetTop === 'number' ? h.canvas.offsetTop : 0;
    for (const layer of [h.nativeViews]) {
        if (!layer) continue;
        layer.style.left = `${left}px`;
        layer.style.top = `${top}px`;
        layer.style.right = 'auto';
        layer.style.bottom = 'auto';
        layer.style.width = `${w}px`;
        layer.style.height = `${ht}px`;
    }
}

function forwardWheelToCanvas(h, event) {
    const init = {
        deltaX: event.deltaX ?? 0,
        deltaY: event.deltaY ?? 0,
        deltaZ: event.deltaZ ?? 0,
        deltaMode: event.deltaMode ?? 0,
        clientX: event.clientX ?? 0,
        clientY: event.clientY ?? 0,
        screenX: event.screenX ?? 0,
        screenY: event.screenY ?? 0,
        shiftKey: !!event.shiftKey,
        ctrlKey: !!event.ctrlKey,
        altKey: !!event.altKey,
        metaKey: !!event.metaKey,
        bubbles: false,
        cancelable: true,
    };
    const forwarded = typeof WheelEvent === 'function'
        ? new WheelEvent('wheel', init)
        : Object.assign({ type: 'wheel', defaultPrevented: false, preventDefault() { this.defaultPrevented = true; } }, init);
    rememberWheelSource(forwarded, event);
    h.forwarding = true;
    let notCancelled;
    try { notCancelled = h.canvas.dispatchEvent(forwarded); }
    finally { h.forwarding = false; }
    if (notCancelled === false || forwarded.defaultPrevented) event.preventDefault();
}

const NATIVE_VIEW_STYLE_CSS = '[data-rune-native-view-container]>*{position:absolute;inset:0;width:100%;height:100%;box-sizing:border-box}';
const NATIVE_VIEW_HIDE_CSS = 'position:absolute;display:none;overflow:hidden;box-sizing:border-box;margin:0;padding:0;border:0;pointer-events:none;';
const NATIVE_VIEW_SENTINEL_CSS = 'position:absolute;width:1px;height:1px;opacity:0;overflow:hidden;pointer-events:none;clip-path:inset(50%);';
const NATIVE_VIEW_FOCUSABLE_TAGS = new Set(['IFRAME', 'BUTTON', 'INPUT', 'SELECT', 'TEXTAREA']);

function isNativeViewTarget(h, target) {
    if (!h.nativeViews || !target) return false;
    return target === h.nativeViews || !!h.nativeViews.contains?.(target);
}

function findNativeViewSlotId(h, node) {
    let cur = node;
    while (cur && cur !== h.nativeViews) {
        const id = cur.getAttribute?.('data-rune-native-view-id');
        if (id) return id;
        cur = cur.parentElement;
    }
    return null;
}

function slotHoldsFocus(slot) {
    const active = slot.clipEl.ownerDocument.activeElement;
    if (!active || !slot?.clipEl) return false;
    return active === slot.clipEl || active === slot.containerEl || !!slot.clipEl.contains?.(active);
}

function disarmNativeViewSentinels(h, id = null) {
    if (id !== null) {
        const slot = h.nativeViewSlots.get(id);
        if (slot) {
            slot.startSentinel.tabIndex = -1;
            slot.endSentinel.tabIndex = -1;
        }
        if (h.nativeViewFocusedId === id) h.nativeViewFocusedId = null;
        return;
    }
    for (const slot of h.nativeViewSlots.values()) {
        slot.startSentinel.tabIndex = -1;
        slot.endSentinel.tabIndex = -1;
    }
    h.nativeViewFocusedId = null;
}

function armNativeViewSentinels(h, id) {
    if (h.nativeViewFocusedId && h.nativeViewFocusedId !== id) {
        disarmNativeViewSentinels(h, h.nativeViewFocusedId);
    }
    const slot = h.nativeViewSlots.get(id);
    if (!slot || !slot.visible || slot.inert || slot.fullyOccluded) return;
    slot.startSentinel.tabIndex = 0;
    slot.endSentinel.tabIndex = 0;
    h.nativeViewFocusedId = id;
}

function noteNativeViewIframeFocus(h) {
    if (h.disposed || !h.nativeViews || h.nvEntering || h.nvReclaiming) return;
    const check = () => {
        if (h.disposed || !h.nativeViews || h.nvEntering || h.nvReclaiming) return;
        const active = h.canvas.ownerDocument.activeElement;
        if (!active || !isNativeViewTarget(h, active)) return;
        const id = findNativeViewSlotId(h, active);
        if (!id) return;
        const slot = h.nativeViewSlots.get(id);
        if (!slot) return;
        if (active === slot.startSentinel || active === slot.endSentinel) return;
        if (h.nativeViewFocusedId === id) return;
        armNativeViewSentinels(h, id);
        h.send({ kind: 'native_view_focus', event: 'clicked_in', id });
    };
    check();
    queueMicrotask(check);
}

function isNativeViewNodeHidden(el) {
    if (!el || el.hidden || el.inert || el.hasAttribute?.('inert')) return true;
    const st = el.style;
    if (st && (st.display === 'none' || st.visibility === 'hidden')) return true;
    return false;
}

function isNativeViewFocusable(el) {
    if (!el || el.disabled || typeof el.focus !== 'function') return false;
    if (el.hasAttribute?.('data-rune-nv-sentinel')) return false;
    const tag = el.tagName;
    if (tag === 'INPUT' && el.type === 'hidden') return false;
    const rawTab = el.getAttribute?.('tabindex');
    if (rawTab !== null && rawTab !== undefined && rawTab !== '') {
        const parsed = Number.parseInt(rawTab, 10);
        if (Number.isFinite(parsed)) return parsed >= 0;
    }
    if (typeof el.tabIndex === 'number' && el.tabIndex < 0) return false;
    if (NATIVE_VIEW_FOCUSABLE_TAGS.has(tag)) return true;
    if (tag === 'A' && (el.hasAttribute?.('href') || (typeof el.href === 'string' && el.href.length > 0))) return true;
    if ((tag === 'AUDIO' || tag === 'VIDEO') && (el.controls || el.hasAttribute?.('controls'))) return true;
    const ce = el.getAttribute?.('contenteditable');
    if (ce !== null && ce !== undefined && ce.toLowerCase() !== 'false') return true;
    return false;
}

function* iterNativeViewFocusables(root, backward = false) {
    const kids = root?.children;
    if (!kids?.length) return;
    if (!backward) {
        const stack = [];
        for (let i = kids.length - 1; i >= 0; i--) stack.push(kids[i]);
        while (stack.length) {
            const node = stack.pop();
            if (isNativeViewNodeHidden(node)) continue;
            if (isNativeViewFocusable(node)) yield node;
            const next = node.children;
            if (next?.length) {
                for (let i = next.length - 1; i >= 0; i--) stack.push(next[i]);
            }
        }
        return;
    }
    const stack = [];
    const expanded = [];
    for (let i = 0; i < kids.length; i++) {
        stack.push(kids[i]);
        expanded.push(false);
    }
    while (stack.length) {
        const node = stack.pop();
        const done = expanded.pop();
        if (done) {
            if (isNativeViewFocusable(node)) yield node;
            continue;
        }
        if (isNativeViewNodeHidden(node)) continue;
        stack.push(node);
        expanded.push(true);
        const next = node.children;
        if (next?.length) {
            for (let i = 0; i < next.length; i++) {
                stack.push(next[i]);
                expanded.push(false);
            }
        }
    }
}

function firstNativeViewFocusable(root, backward = false) {
    for (const el of iterNativeViewFocusables(root, backward)) return el;
    return null;
}

function canScrollNativeViewAncestors(target, stopAt, dx, dy) {
    let cur = target;
    while (cur && cur !== stopAt) {
        const cs = typeof getComputedStyle === 'function' ? getComputedStyle(cur) : null;
        const oy = cs?.overflowY || cur.style?.overflowY || cur.style?.overflow || '';
        const ox = cs?.overflowX || cur.style?.overflowX || cur.style?.overflow || '';
        if (dy !== 0 && (oy === 'auto' || oy === 'scroll') && typeof cur.scrollHeight === 'number' && typeof cur.clientHeight === 'number' && cur.scrollHeight > cur.clientHeight + 1) {
            const top = cur.scrollTop ?? 0;
            if ((dy > 0 && top + cur.clientHeight < cur.scrollHeight - 1) || (dy < 0 && top > 1)) return true;
        }
        if (dx !== 0 && (ox === 'auto' || ox === 'scroll') && typeof cur.scrollWidth === 'number' && typeof cur.clientWidth === 'number' && cur.scrollWidth > cur.clientWidth + 1) {
            const left = cur.scrollLeft ?? 0;
            if ((dx > 0 && left + cur.clientWidth < cur.scrollWidth - 1) || (dx < 0 && left > 1)) return true;
        }
        cur = cur.parentElement;
    }
    return false;
}

function restoreRuneFocusFromNativeView(h) {
    if (h.disposed) return;
    if (h.fields.activeEditor()) return;
    if (h.hostFocus?.exiting) return;
    if (h.hostFocus && !h.hostFocus.focused) {
        const active = h.canvas.ownerDocument.activeElement;
        if (active && typeof active.blur === 'function') {
            try { active.blur(); } catch {}
        }
        return;
    }
    if (!h.page) {
        try { h.canvas.focus({ preventScroll: true }); } catch {}
        return;
    }
    const active = h.canvas.ownerDocument.activeElement;
    if (active && isNativeViewTarget(h, active) && typeof active.blur === 'function') {
        try { active.blur(); } catch {}
    }
}

function scheduleNativeViewReclaim(h, targetId, forceIfBody = false) {
    const gen = ++h.nvFocusGen;
    queueMicrotask(() => {
        if (h.disposed || h.nvFocusGen !== gen) return;
        const active = h.canvas.ownerDocument.activeElement;
        let inside = false;
        if (targetId !== null && targetId !== undefined) {
            const slot = h.nativeViewSlots.get(String(targetId));
            inside = slot ? slotHoldsFocus(slot) : false;
        } else {
            inside = !!(active && isNativeViewTarget(h, active));
        }
        const fellToBody = forceIfBody && (!active || active === h.canvas.ownerDocument.body || active === h.canvas.ownerDocument.documentElement);
        disarmNativeViewSentinels(h, targetId !== null && targetId !== undefined ? String(targetId) : null);
        if (!inside && !fellToBody) return;
        h.nvReclaiming = true;
        try {
            restoreRuneFocusFromNativeView(h);
        } finally {
            h.nvReclaiming = false;
        }
    });
}

function ensureNativeViewsLayer(h) {
    if (h.nativeViews) return h.nativeViews;
    const document = h.canvas.ownerDocument;
    const layer = document.createElement('div');
    layer.setAttribute('data-rune-native-views', '');
    if (h.canvas.id) layer.setAttribute('data-rune-canvas-id', h.canvas.id);
    if (h.page) {
        layer.style.cssText = `position:absolute;left:0;top:0;width:100%;height:${h.pageHeight || 0}px;overflow:hidden;overflow:clip;pointer-events:none;z-index:2;`;
    } else if (h.embedded && h.canvas.parentElement) {
        layer.style.cssText = 'position:absolute;inset:0;overflow:hidden;pointer-events:none;z-index:2;';
    } else {
        layer.style.cssText = 'position:fixed;inset:0;overflow:hidden;pointer-events:none;z-index:2;';
    }
    if (h.translation) layer.style.translate = h.translation;
    if (h.a11y?.parentElement) h.a11y.parentElement.insertBefore(layer, h.a11y.nextElementSibling);
    else h.canvas.after(layer);
    if (!h.nativeViewStyle && document.head) {
        const style = document.createElement('style');
        style.setAttribute('data-rune-native-view-style', '');
        style.textContent = NATIVE_VIEW_STYLE_CSS;
        document.head.append(style);
        h.nativeViewStyle = style;
    }
    const listenLayer = (name, handler, options) => {
        layer.addEventListener(name, handler, options);
        h.nvListeners.push(() => layer.removeEventListener(name, handler, options));
    };
    listenLayer('focusin', event => {
        if (h.disposed || h.nvReclaiming) return;
        const target = event.target;
        const id = findNativeViewSlotId(h, target);
        if (!id) return;
        const sentinel = target?.getAttribute?.('data-rune-nv-sentinel');
        if (sentinel === 'start' || sentinel === 'end') {
            disarmNativeViewSentinels(h, id);
            h.send({ kind: 'native_view_focus', event: 'tabbed_out', id, backward: sentinel === 'start' });
            return;
        }
        armNativeViewSentinels(h, id);
        if (h.nvEntering === id) return;
        h.send({ kind: 'native_view_focus', event: 'clicked_in', id });
    });
    listenLayer('focusout', event => {
        if (h.disposed || h.nvEntering || h.nvReclaiming) return;
        const id = findNativeViewSlotId(h, event.target);
        if (!id) return;
        const slot = h.nativeViewSlots.get(id);
        const related = event.relatedTarget;
        if (related && slot && (related === slot.clipEl || slot.clipEl.contains?.(related))) return;
        disarmNativeViewSentinels(h, id);
        if (related && (ownsBridgeTarget(h, related))) return;
        queueMicrotask(() => {
            if (h.disposed || h.nvEntering || h.nvReclaiming) return;
            const active = h.canvas.ownerDocument.activeElement;
            if (active && (ownsBridgeTarget(h, active))) return;
            if (typeof document.hasFocus === 'function' && !document.hasFocus()) return;
            h.send({ kind: 'native_view_focus', event: 'blurred', id });
        });
    });
    listenLayer('keydown', event => {
        if (h.disposed || event.key !== 'Tab' || event.isComposing || event.keyCode === 229) return;
        if (event.ctrlKey || event.metaKey || event.altKey) return;
        const id = findNativeViewSlotId(h, event.target);
        if (!id) return;
        const slot = h.nativeViewSlots.get(id);
        if (!slot || !slot.visible || slot.inert || slot.fullyOccluded) return;
        const boundary = firstNativeViewFocusable(slot.containerEl, !event.shiftKey);
        if (!boundary) return;
        const atBoundary = event.target === boundary || event.target === slot.containerEl;
        if (!atBoundary) return;
        disarmNativeViewSentinels(h, id);
        h.send({ kind: 'native_view_focus', event: 'tabbed_out', id, backward: !!event.shiftKey });
        if (!h.hostFocus?.exiting) event.preventDefault?.();
    });
    listenLayer('wheel', event => {
        if (h.disposed || h.forwarding || event.defaultPrevented) return;
        if (canScrollNativeViewAncestors(event.target, layer, event.deltaX ?? 0, event.deltaY ?? 0)) return;
        forwardWheelToCanvas(h, event);
    }, { passive: false });
    h.nativeViews = layer;
    syncEmbeddedMirrorBox(h);
    return layer;
}

// Attaches a Rust-owned `NativeView` slot's `(clipEl, containerEl)` pair into the canvas-aligned
// `[data-rune-native-views]` overlay layer with Tab boundary sentinels.
function attachNativeView(h, id, clipEl, containerEl) {
    if (h.disposed || !clipEl || !containerEl) return;
    const key = String(id);
    const layer = ensureNativeViewsLayer(h);
    const existing = h.nativeViewSlots.get(key);
    if (existing) {
        existing.startSentinel.remove();
        existing.endSentinel.remove();
    }
    const document = h.canvas.ownerDocument;
    const startSentinel = document.createElement('div');
    startSentinel.setAttribute('data-rune-nv-sentinel', 'start');
    startSentinel.setAttribute('aria-hidden', 'true');
    startSentinel.tabIndex = -1;
    startSentinel.style.cssText = NATIVE_VIEW_SENTINEL_CSS;
    const endSentinel = document.createElement('div');
    endSentinel.setAttribute('data-rune-nv-sentinel', 'end');
    endSentinel.setAttribute('aria-hidden', 'true');
    endSentinel.tabIndex = -1;
    endSentinel.style.cssText = NATIVE_VIEW_SENTINEL_CSS;

    if (containerEl.parentElement !== clipEl) clipEl.insertBefore(containerEl, null);
    clipEl.insertBefore(startSentinel, containerEl);
    clipEl.insertBefore(endSentinel, null);
    if (clipEl.parentElement !== layer) layer.insertBefore(clipEl, null);
    h.nativeViewSlots.set(key, {
        id: key,
        clipEl,
        containerEl,
        startSentinel,
        endSentinel,
        visible: false,
        inert: true,
        fullyOccluded: false,
    });
}

// Synchronizes visible hosted `El::native_view` DOM wrappers without reparenting live iframes
// (stacking order is applied via CSS `z-index` on each clip wrapper).
function syncNativeViews(h, items) {
    if (h.disposed) return;
    for (const [id, slot] of h.nativeViewSlots) {
        if (!h.nativeViews || slot.clipEl.parentElement !== h.nativeViews) {
            if (h.nativeViewFocusedId === id) h.nativeViewFocusedId = null;
            h.nativeViewSlots.delete(id);
        }
    }
    if (!h.nativeViews && !items.length) return;
    const seen = new Set();
    let needsReclaim = false;
    for (const item of items) {
        const id = String(item.id);
        seen.add(id);
        const slot = h.nativeViewSlots.get(id);
        if (!slot) continue;
        const [cx, cy, cw, ch] = item.c;
        const [ix, iy, iw, ih] = item.i;
        const rad = item.r ?? 0;
        const inert = !!item.in;
        const occ = !!item.occ;
        const z = item.z ?? 1;
        const cp = item.cp ?? '';
        const interactive = !inert && !occ;

        if ((inert || occ) && slotHoldsFocus(slot)) {
            disarmNativeViewSentinels(h, id);
            needsReclaim = true;
        }
        let clipCss = `position:absolute;left:${cx}px;top:${cy}px;width:${cw}px;height:${ch}px;overflow:hidden;box-sizing:border-box;margin:0;padding:0;border:0;display:block;visibility:${occ ? 'hidden' : 'visible'};pointer-events:${interactive ? 'auto' : 'none'};z-index:${z};`;
        if (item.o !== undefined) clipCss += `opacity:${item.o};`;
        if (cp) clipCss += `clip-path:${cp};`;
        if (slot.clipEl.style.cssText !== clipCss) slot.clipEl.style.cssText = clipCss;
        slot.clipEl.inert = !interactive;

        let innerCss = `position:absolute;left:${ix}px;top:${iy}px;width:${iw}px;height:${ih}px;overflow:hidden;box-sizing:border-box;margin:0;padding:0;border:0;pointer-events:${interactive ? 'auto' : 'none'};`;
        if (rad > 0) innerCss += `border-radius:${rad}px;`;
        if (slot.containerEl.style.cssText !== innerCss) slot.containerEl.style.cssText = innerCss;

        slot.visible = true;
        slot.inert = inert;
        slot.fullyOccluded = occ;
    }
    for (const [id, slot] of h.nativeViewSlots) {
        if (!seen.has(id) && slot.visible) {
            if (slotHoldsFocus(slot)) needsReclaim = true;
            disarmNativeViewSentinels(h, id);
            if (slot.clipEl.style.cssText !== NATIVE_VIEW_HIDE_CSS) {
                slot.clipEl.style.cssText = NATIVE_VIEW_HIDE_CSS;
            }
            slot.clipEl.inert = true;
            slot.visible = false;
            slot.inert = true;
            slot.fullyOccluded = false;
        }
    }
    if (needsReclaim) scheduleNativeViewReclaim(h, null, true);
}

// Executes a deferred Rune -> DOM focus command (`enter` or `reclaim`) on the next microtask.
function focusNativeView(h, cmd) {
    if (h.disposed || !cmd) return;
    if (cmd.kind === 'reclaim') {
        scheduleNativeViewReclaim(h, cmd.id ?? null, false);
        return;
    }
    if (cmd.kind !== 'enter') return;
    const id = String(cmd.id);
    const seq = cmd.seq;
    const backward = !!cmd.backward;
    const gen = ++h.nvFocusGen;
    queueMicrotask(() => {
        if (h.disposed || h.nvFocusGen !== gen) return;
        const slot = h.nativeViewSlots.get(id);
        if (!slot || !slot.visible || slot.inert || slot.fullyOccluded || slot.clipEl.parentElement !== h.nativeViews) {
            h.send({ kind: 'native_view_focus', event: 'refused', id, seq });
            return;
        }
        let accepted = false;
        h.nvEntering = id;
        try {
            for (const cand of iterNativeViewFocusables(slot.containerEl, backward)) {
                try { cand.focus({ preventScroll: true }); } catch {}
                const active = h.canvas.ownerDocument.activeElement;
                if (active === cand || (active && slot.containerEl.contains?.(active))) {
                    accepted = true;
                    break;
                }
            }
        } finally {
            h.nvEntering = null;
        }
        if (accepted) {
            armNativeViewSentinels(h, id);
            h.send({ kind: 'native_view_focus', event: 'entered', id, seq });
        } else {
            restoreRuneFocusFromNativeView(h);
            h.send({ kind: 'native_view_focus', event: 'refused', id, seq });
        }
    });
}

// Whether browser DOM focus currently sits inside any hosted native view on this bridge.
function hasNativeViewFocus(h) {
    if (h.disposed || !h.nativeViews) return false;
    const active = h.canvas.ownerDocument.activeElement;
    return !!(active && isNativeViewTarget(h, active));
}

// Detaches all hosted native view wrappers (preserving live app-owned containers and children)
// and tears down the `[data-rune-native-views]` layer and its listeners.
function detachNativeViews(h) {
    h.nvFocusGen += 1;
    h.nativeViewFocusedId = null;
    for (const off of h.nvListeners) off();
    h.nvListeners.length = 0;
    for (const slot of h.nativeViewSlots.values()) {
        slot.startSentinel.remove();
        slot.endSentinel.remove();
        if (slot.clipEl.parentElement === h.nativeViews) slot.clipEl.remove();
    }
    h.nativeViewSlots.clear();
    h.nativeViews?.remove();
    h.nativeViews = null;
    h.nativeViewStyle?.remove();
    h.nativeViewStyle = null;
}

const registries = new WeakMap();
let rawHandle = 0;

// Called synchronously by the browser reactor. Take an i64 id directly as a
// BigInt. No ids or pointers are round-tripped through floating-point JSON.
export function nativeViewImport(memory, document, operation, rawId, name) {
    if (!document?.createElement || !rawId) return 0;
    const id = typeof rawId === 'bigint' ? String(BigInt.asUintN(64, rawId)) : String(rawId);
    let registry = registries.get(memory);
    let pair = registry?.get(id);
    try {
        if (operation === 0) {
            if (pair) return pair.handle;
            if (!registry) registries.set(memory, registry = new Map());
            // Raw handles are process-local and use zero to indicate an unavailable DOM.
            rawHandle = ((rawHandle + 1) >>> 0) || 1;
            const clip = document.createElement('div');
            clip.setAttribute('data-rune-native-view-id', id);
            clip.style.cssText = NATIVE_VIEW_HIDE_CSS;
            const container = document.createElement('div');
            container.setAttribute('data-rune-native-view-container', '');
            container.setAttribute('data-raw-handle', String(rawHandle));
            container.style.cssText = 'position:absolute;left:0;top:0;width:0;height:0;overflow:hidden;box-sizing:border-box;margin:0;padding:0;border:0;pointer-events:auto;';
            clip.appendChild(container);
            registry.set(id, {handle: rawHandle, clip, container, host: null});
            return rawHandle;
        }
        if (!pair) return 0;
        if (operation === 1) {
            return (pair.host && pair.clip.parentElement === pair.host.nativeViews ? 1 : 0) |
                (pair.container.childElementCount > 0 ? 2 : 0);
        }
        if (operation === 4) {
            registry.delete(id);
            // Dropping a Swift reference may occur while processing an event.
            // Defer DOM blur callbacks until the current Wasm stack unwinds.
            queueMicrotask(() => removePair(pair, id));
            return 1;
        }
        if (!name || (operation !== 2 && operation !== 3)) return 0;
        if (operation === 2) {
            const element = document.getElementById(name);
            if (!element || element === pair.container || element.contains(pair.container)) return 0;
            if (element.parentElement !== pair.container) pair.container.appendChild(element);
            return 1;
        }
        // The container may be detached from document during an island change.
        const child = Array.from(pair.container.children).find(node => node.id === name);
        if (!child) return 0;
        pair.container.removeChild(child);
        return 1;
    } catch {
        return 0;
    }
}

function removePair(pair, id) {
    const host = pair.host;
    if (host) {
        const slot = host.nativeViewSlots.get(id);
        if (slot?.clipEl === pair.clip) {
            disarmNativeViewSentinels(host, id);
            slot.startSentinel.remove();
            slot.endSentinel.remove();
            host.nativeViewSlots.delete(id);
        }
        pair.host = null;
    }
    pair.clip.remove();
}

export function nativeViewElement(memory, id) {
    return registries.get(memory)?.get(String(id))?.container ?? null;
}

export function mountNativeViews(canvas, memory, send, options) {
    const {a11y, hostFocus, fields, embedded, page, menuOpen, signal} = options;
    const h = {canvas, send, a11y, hostFocus, fields, embedded, page, menuOpen,
        disposed: false, nvFocusGen: 0, nvListeners: [], nativeViewSlots: new Map()};
    const win = canvas.ownerDocument.defaultView;
    win.addEventListener('blur', () => noteNativeViewIframeFocus(h), {signal});
    signal.addEventListener('abort', () => {
        h.disposed = true;
        const registry = registries.get(memory);
        for (const id of h.nativeViewSlots.keys()) {
            const pair = registry?.get(id);
            if (pair?.host === h) pair.host = null;
        }
        detachNativeViews(h);
    }, {once:true});
    return {
        get layer() { return h.nativeViews; },
        element(id) { return nativeViewElement(memory, id); },
        contains(node) { return isNativeViewTarget(h, node); },
        focused() { return hasNativeViewFocus(h); },
        place() { if (h.nativeViews) syncEmbeddedMirrorBox(h); },
        translate(value) {
            h.translation = value;
            if (h.nativeViews) h.nativeViews.style.translate = value;
        },
        setHeight(value) {
            h.pageHeight = value;
            if (h.nativeViews && page) h.nativeViews.style.height = value + 'px';
        },
        sync(packet) {
            if (h.disposed || !packet) return;
            if (packet.slots) {
                const registry = registries.get(memory);
                for (const {id} of packet.slots) {
                    const pair = registry?.get(String(id));
                    if (!pair || (pair.host === h && pair.clip.parentElement === h.nativeViews)) continue;
                    if (pair.host && pair.host !== h) removePair(pair, String(id));
                    pair.host = h;
                    attachNativeView(h, id, pair.clip, pair.container);
                }
                syncNativeViews(h, packet.slots);
            }
            if (packet.command) focusNativeView(h, packet.command);
        }
    };
}
