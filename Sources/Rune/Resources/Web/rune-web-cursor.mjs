// Sets `canvas`'s CSS cursor, or clears it when `css` is empty. Clears first so a rejected
// value never leaves a prior cursor behind: Safari reads `image-set()` in a cursor only with
// its `-webkit-` prefix, and Firefox ignores `image-set()` in `cursor` and falls back to `url()`.
const CURSOR_FALLBACKS = {
    'all-scroll': 'move',
    'n-resize': 'ns-resize',
    's-resize': 'ns-resize',
    'e-resize': 'ew-resize',
    'w-resize': 'ew-resize',
    alias: 'pointer',
    copy: 'default',
    wait: 'progress'
};

export function setCursor(canvas, css) {
    canvas.style.removeProperty('cursor');
    if (!css) return '';
    canvas.style.cursor = css;
    if (!canvas.style.cursor) canvas.style.cursor = `-webkit-${css}`;
    if (!canvas.style.cursor && css.startsWith('image-set(')) {
        const fallback = css.replace(/^image-set\(\s*(url\((?:"[^"]*"|'[^']*'|[^)]*)\))\s+[^)]*\)/, '$1');
        if (fallback !== css) canvas.style.cursor = fallback;
    }
    if (!canvas.style.cursor && Object.hasOwn(CURSOR_FALLBACKS, css)) {
        canvas.style.cursor = CURSOR_FALLBACKS[css];
    }
    if (!canvas.style.cursor) canvas.style.cursor = 'default';
    return canvas.style.cursor;
}

// Each reactor assigns an ID while a cursor image remains in its 32-entry LRU.
export function mountRuneCursor(canvas) {
    const previous = canvas.style.cursor;
    const entries = new Map();
    let applied;
    function release(entry) {
        if (entry?.url) URL.revokeObjectURL(entry.url);
    }
    return {
        update({ css, id, evict, png, error }) {
            if (evict !== undefined) {
                release(entries.get(evict));
                entries.delete(evict);
            }
            if (id !== undefined) {
                if (!entries.has(id)) {
                    let url;
                    if (png) {
                        const data = Uint8Array.from(atob(png), c => c.charCodeAt(0));
                        url = URL.createObjectURL(new Blob([data], {type: 'image/png'}));
                        css = css.replace('{url}', url);
                    }
                    if (error) console.warn(error);
                    entries.set(id, {css, url});
                }
                css = entries.get(id).css;
            }
            applied = setCursor(canvas, css);
        },
        dispose() {
            if (canvas.style.cursor === applied) canvas.style.cursor = previous;
            for (const entry of entries.values()) release(entry);
            entries.clear();
        }
    };
}
