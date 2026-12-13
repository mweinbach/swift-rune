import { forwardCanvasPointer } from './rune-web-pointer.mjs';

// The visible endpoints are in zoomed window points. Keep their 44px touch
// targets above the selection menu without intercepting the rest of the page.
export function mountTouchHandles(canvas, send, signal) {
    const doc = canvas.ownerDocument;
    const win = doc.defaultView;
    let root, start, end, drag, pose, disposed = false;
    let generation = 0;

    function release(cancelled, defer = false) {
        if (!drag) return;
        const {element, id} = drag;
        drag = null;
        const token = ++generation;
        try { if (element.hasPointerCapture?.(id)) element.releasePointerCapture(id); } catch {}
        function notify() {
            if (!disposed && token === generation) send({kind: 'touch_handle_release', cancelled});
        }
        if (defer) queueMicrotask(notify);
        else notify();
    }

    function makeHandle(which) {
        const el = doc.createElement('div');
        el.setAttribute('data-rune-touch-handle', which);
        el.style.cssText = 'position:fixed;left:0;top:0;width:44px;height:44px;pointer-events:auto;touch-action:none;cursor:grab;box-sizing:border-box;display:none';
        const stem = doc.createElement('div'), dot = doc.createElement('div');
        stem.style.cssText = 'position:absolute;left:21px;width:2px;background:var(--rune-selection-handle,#2563eb);border-radius:1px;pointer-events:none';
        dot.style.cssText = 'position:absolute;left:16px;top:16px;width:12px;height:12px;border-radius:50%;background:var(--rune-selection-handle,#2563eb);box-shadow:0 1px 3px rgba(0,0,0,.28);pointer-events:none';
        el.append(stem, dot);
        root.append(el);

        function capture(event) {
            if (disposed || drag?.id !== event.pointerId || drag?.which !== which) return false;
            event.preventDefault();
            event.stopPropagation();
            return true;
        }
        el.addEventListener('pointerdown', event => {
            if (disposed || !pose?.[which]?.visible) return;
            event.preventDefault();
            event.stopPropagation();
            if (event.pointerType !== 'touch') {
                release(true);
                sync({visible: false});
                forwardCanvasPointer(canvas, 'pointerdown', event);
                return;
            }
            if (drag) return;
            try { el.setPointerCapture(event.pointerId); } catch {}
            const box = canvas.getBoundingClientRect(), anchor = pose[which];
            const y = (anchor.top + anchor.bottom) * 0.5;
            generation++;
            drag = {element: el, id: event.pointerId, which, offsetY: y - (event.clientY - box.top)};
            const accepted = send({kind: 'touch_handle_grab', handle: which, x: event.clientX - box.left, y});
            if (accepted === false) release(true);
        }, {signal});
        el.addEventListener('pointermove', event => {
            if (!capture(event)) return;
            const box = canvas.getBoundingClientRect();
            send({kind: 'touch_handle_drag', x: event.clientX - box.left, y: event.clientY - box.top + drag.offsetY});
        }, {signal});
        for (const name of ['pointerup', 'pointercancel', 'lostpointercapture']) {
            el.addEventListener(name, event => {
                if (capture(event)) release(name !== 'pointerup');
            }, {signal});
        }
        return {el, stem};
    }

    function position() {
        if (!pose?.visible || disposed) return;
        const box = canvas.getBoundingClientRect();
        for (const which of ['start', 'end']) {
            const {el, stem} = which === 'start' ? start : end;
            const a = pose[which];
            el.style.display = a.visible ? '' : 'none';
            if (!a.visible) continue;
            const height = Math.max(4, a.bottom - a.top);
            el.style.left = (box.left + a.x - 22) + 'px';
            el.style.top = (box.top + (which === 'start' ? a.top - 28 : a.bottom - 16)) + 'px';
            stem.style.top = (which === 'start' ? 28 : 16 - height) + 'px';
            stem.style.height = height + 'px';
        }
    }

    function sync(next) {
        if (!next || disposed) return;
        pose = next;
        if (drag && (!next.visible || !next[drag.which]?.visible)) release(true, true);
        if (!next.visible) {
            if (root) root.style.display = 'none';
            return;
        }
        if (!root) {
            root = doc.createElement('div');
            root.setAttribute('data-rune-touch-handles', '');
            root.setAttribute('aria-hidden', 'true');
            root.style.cssText = 'position:fixed;inset:0;pointer-events:none;z-index:2147483646;user-select:none;-webkit-user-select:none';
            start = makeHandle('start');
            end = makeHandle('end');
            doc.body.append(root);
            win.addEventListener('resize', position, {signal});
            doc.addEventListener('scroll', position, {capture: true, passive: true, signal});
        }
        root.style.display = '';
        position();
    }

    function dispose() {
        disposed = true;
        release(true);
        root?.remove();
        pose = root = start = end = null;
    }
    signal.addEventListener('abort', dispose, {once: true});
    return {sync, position, dispose, contains: node => Boolean(node?.nodeType && root?.contains(node))};
}
