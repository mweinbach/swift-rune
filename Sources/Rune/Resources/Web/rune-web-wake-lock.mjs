// Screen Wake Lock for `App.keepAwake` / `Tx.setKeepAwake` (upstream 38695c064,
// `platform/web/bridge.js` `syncKeepAwake`). Fails soft when the API is unsupported or the
// request is denied, and re-acquires automatically when the document becomes visible again
// (browsers release a screen wake lock whenever the page is hidden).

function releaseWakeLockSentinel(sentinel) {
    try {
        const p = sentinel?.release?.();
        if (p && typeof p.catch === 'function') p.catch(() => {});
    } catch {}
}

/// Creates the wake-lock state for one mounted canvas. `doc` and `nav` default to the page's.
export function createRuneWakeLock({ doc = globalThis.document, nav = globalThis.navigator } = {}) {
    const h = { wanted: false, sentinel: null, pending: false, gen: 0, disposed: false };

    function request() {
        if (h.disposed || !h.wanted) return;
        if (h.sentinel && !h.sentinel.released) return;
        if (h.pending) return;
        if (doc && doc.visibilityState === 'hidden') return;
        const wakeLock = nav?.wakeLock;
        if (!wakeLock || typeof wakeLock.request !== 'function') return;
        const gen = ++h.gen;
        h.pending = true;
        let req;
        try {
            req = Promise.resolve(wakeLock.request('screen'));
        } catch {
            h.pending = false;
            return;
        }
        req.then(sentinel => {
            if (h.gen !== gen || h.disposed || !h.wanted) {
                releaseWakeLockSentinel(sentinel);
                return;
            }
            h.pending = false;
            h.sentinel = sentinel;
            if (typeof sentinel?.addEventListener === 'function') {
                sentinel.addEventListener('release', () => {
                    if (h.sentinel === sentinel) h.sentinel = null;
                }, { once: true });
            }
        }).catch(() => {
            if (h.gen === gen) h.pending = false;
        });
    }

    /// Requests (`true`) or releases (`false`) the screen wake lock.
    function sync(enabled) {
        const want = !!enabled && !h.disposed;
        h.wanted = want;
        if (!want) {
            h.gen++;
            h.pending = false;
            const sentinel = h.sentinel;
            h.sentinel = null;
            if (sentinel) releaseWakeLockSentinel(sentinel);
            return;
        }
        request();
    }

    const onVisibility = () => {
        if (h.disposed) return;
        if (doc?.visibilityState === 'visible' && h.wanted) request();
    };
    doc?.addEventListener?.('visibilitychange', onVisibility);

    return {
        sync,
        get wanted() { return h.wanted; },
        get held() { return Boolean(h.sentinel && !h.sentinel.released); },
        dispose() {
            sync(false);
            h.disposed = true;
            doc?.removeEventListener?.('visibilitychange', onVisibility);
        },
    };
}
