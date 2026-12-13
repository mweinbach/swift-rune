// Browser canvas file drag-and-drop routing (upstream bf28c3b5a, `platform/web/bridge.js`).
// File drags over the canvas route first to hit-tested Rune `El.onDropFileHandles` targets
// (hover, move, feedback) and fall back to a focused text field's paste (#2157) only when no
// Rune drop target claims the drop. Elsewhere preventDefault keeps the browser from navigating
// away to open the file.

/// Most files offered from one drop (`MAX_WEB_FILES`).
export const MAX_DROP_FILES = 32;

const EFFECTS = ['none', 'copy', 'move', 'link'];

function hasDragType(transfer, type) {
    const types = transfer?.types;
    if (!types) return false;
    if (typeof types.includes === 'function') return types.includes(type);
    if (typeof types.contains === 'function') return types.contains(type);
    return typeof types[Symbol.iterator] === 'function' && Array.from(types).includes(type);
}

export function hasDraggedFiles(event) {
    const transfer = event?.dataTransfer;
    return hasDragType(transfer, 'Files') || (transfer?.files?.length ?? 0) > 0;
}

export function hasDraggedText(event) {
    return hasDragType(event?.dataTransfer, 'text/plain');
}

/// Modifier keys and `effectAllowed` sent with each drag event.
export function dragMeta(event) {
    return {
        shift: !!event?.shiftKey,
        ctrl: !!event?.ctrlKey,
        alt: !!event?.altKey,
        cmd: !!event?.metaKey,
        allowed: String(event?.dataTransfer?.effectAllowed || 'all'),
    };
}

/// Decodes the host's `rune_web_drop_state` word (bits 0-1 effect, bit 3 claimed).
export function decodeDropState(code) {
    const word = Number(code) | 0;
    return { effect: EFFECTS[word & 3], claimed: (word & 8) !== 0 };
}

/// Mounts the drop routing on `targets`. `send` delivers an event to the host, `dropState` reads
/// the host's answer right after it, `point` maps a DOM event to a canvas-local point (or null),
/// `offer`/`settle` register and release the dropped `File`s, `fallbackEffect` is the
/// `dropEffect` when no Rune target wants the drag, and `fallback(event, files)` pastes into a
/// focused field when no Rune target claimed the drop.
export function mountRuneDrop(targets, { send, dropState, point, offer, settle, fallbackEffect, fallback, isSurface, signal } = {}) {
    let active = false;
    const surface = isSurface ?? (target => targets.includes(target));
    const read = () => decodeDropState(dropState?.() ?? 0);
    const onDragOver = event => {
        const files = hasDraggedFiles(event);
        if (!files && !hasDraggedText(event)) return;
        if (files) event.preventDefault();
        active = true;
        const pt = point?.(event);
        const payload = { kind: files ? 'file_drag_over' : 'text_drag_over', ...dragMeta(event) };
        if (pt) { payload.x = pt.x; payload.y = pt.y; }
        send(payload);
        const { effect } = read();
        // Leave ordinary browser text editing alone unless Rune accepts the drag.
        if (files) {
            event.dataTransfer.dropEffect = effect !== 'none' ? effect : (fallbackEffect?.() ?? 'none');
        } else if (effect !== 'none') {
            event.preventDefault();
            event.dataTransfer.dropEffect = effect;
        }
    };
    const onDragLeave = event => {
        if (!active || surface(event.relatedTarget)) return;
        active = false;
        send({ kind: 'file_drag_leave' });
    };
    const onDrop = event => {
        const fileList = event.dataTransfer?.files;
        if (!fileList?.[0]) {
            if (hasDraggedText(event)) {
                active = false;
                let text = '';
                try { text = event.dataTransfer.getData?.('text/plain') ?? ''; } catch {}
                if (!text) {
                    send({ kind: 'file_drag_leave' });
                    return;
                }
                const payload = { kind: 'text_drop', text, ...dragMeta(event) };
                const pt = point?.(event);
                if (pt) { payload.x = pt.x; payload.y = pt.y; }
                send(payload);
                if (read().claimed) event.preventDefault();
                return;
            }
            if (active) {
                active = false;
                send({ kind: 'file_drag_leave' });
            }
            return;
        }
        event.preventDefault();
        active = false;
        // Snapshot the `FileList` synchronously before any `await` (browsers clear it once `drop` yields).
        const rawFiles = [...fileList].slice(0, MAX_DROP_FILES);
        const dropped = offer ? offer(rawFiles) : [];
        const pt = point?.(event);
        const payload = { kind: 'file_drop', files: dropped, ...dragMeta(event) };
        if (pt) { payload.x = pt.x; payload.y = pt.y; }
        let claimed = false;
        try {
            send(payload);
            claimed = read().claimed;
        } finally {
            settle?.(dropped);
        }
        if (!claimed) return fallback?.(event, rawFiles);
    };
    for (const target of targets) {
        if (!target?.addEventListener) continue;
        target.addEventListener('dragenter', onDragOver, { signal });
        target.addEventListener('dragover', onDragOver, { signal });
        target.addEventListener('dragleave', onDragLeave, { signal });
        target.addEventListener('drop', onDrop, { signal });
    }
    return { get active() { return active; } };
}
