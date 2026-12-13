// rune-image/src/from_url.js (MIT, Copyright (c) 2026 Anomaly)
export const DEFAULT_MAX_FETCH_BYTES = 256 * 1024 * 1024;
export const DEFAULT_FETCH_TIMEOUT_MS = 30_000;

const inFlightFetches = new Map();

function sizeLimitError(cap) {
    const err = new Error(`response exceeds maximum size of ${cap} bytes`);
    err.runeLimit = true;
    return err;
}

function timeoutError(timeoutMs) {
    const err = new Error(`fetch timed out after ${timeoutMs}ms`);
    err.name = 'TimeoutError';
    return err;
}

function abortError(reason) {
    if (reason instanceof Error) return reason;
    const err = new Error(typeof reason === 'string' && reason ? reason : 'fetch aborted');
    err.name = 'AbortError';
    return err;
}

function parseContentLength(headers) {
    const raw = headers?.get?.('content-length');
    if (raw == null) return null;
    let max = null;
    for (const part of String(raw).split(',')) {
        const trimmed = part.trim();
        if (!/^\d+$/.test(trimmed)) return null;
        const n = Number(trimmed);
        if (max === null || n > max) max = n;
    }
    return max;
}

async function cancelBody(body) {
    if (body && typeof body.cancel === 'function') {
        try { await body.cancel(); } catch {}
    }
}

// Aborts an in-flight `fetchBytes` request registered under `cancelId`, if still active.
export function cancelFetch(cancelId) {
    if (!cancelId) return;
    const abort = inFlightFetches.get(cancelId);
    if (abort) {
        inFlightFetches.delete(cancelId);
        abort();
    }
}

// Fetch `url` (relative to the page) as `[isSvg, mimeType, bytes]` so Swift can validate
// declared image dimensions before the browser decodes its raster. Enforces `maxBytes` via both
// `Content-Length` preflight and streaming `ReadableStream` chunk accounting, aborts after
// `timeoutMs` ms, and supports cancellation via `cancelFetch(cancelId)` or an external `AbortSignal`.
export async function fetchBytes(
    url,
    maxBytes = DEFAULT_MAX_FETCH_BYTES,
    timeoutMs = DEFAULT_FETCH_TIMEOUT_MS,
    cancelId = 0,
    signal = undefined,
    rejectRedirects = false,
) {
    const cap = maxBytes == null ? DEFAULT_MAX_FETCH_BYTES : maxBytes;
    if (typeof cap !== 'number' || !Number.isFinite(cap) || cap < 0) {
        throw new RangeError(`invalid maxBytes: ${cap}`);
    }
    const timeout = timeoutMs == null ? DEFAULT_FETCH_TIMEOUT_MS : timeoutMs;
    if (typeof timeout !== 'number' || !Number.isFinite(timeout) || timeout <= 0) {
        throw new RangeError(`invalid timeoutMs: ${timeout}`);
    }
    const externalSignal = signal && typeof signal === 'object' ? signal : null;
    if (externalSignal?.aborted) {
        throw abortError(externalSignal.reason);
    }

    const base = globalThis.document?.baseURI;
    const target = base ? new URL(url, base) : new URL(url);
    const controller = typeof AbortController === 'function' ? new AbortController() : null;
    let timedOut = false;
    let aborted = false;
    let activeReader = null;
    let abortReject;
    const abortPromise = new Promise((_, reject) => {
        abortReject = reject;
    });
    abortPromise.catch(() => {});

    const triggerAbort = (reason) => {
        if (aborted) return;
        aborted = true;
        const reader = activeReader;
        activeReader = null;
        if (reader) {
            try { reader.cancel(reason).catch(() => {}); } catch {}
        }
        if (controller && !controller.signal.aborted) {
            controller.abort(reason);
        }
        abortReject(reason);
    };

    const raceAbort = (promise) => {
        if (aborted) {
            promise.catch(() => {});
            return abortPromise;
        }
        promise.catch(() => {});
        return Promise.race([promise, abortPromise]);
    };

    const cancelEntry = () => triggerAbort(abortError('fetch aborted'));
    if (cancelId) {
        inFlightFetches.set(cancelId, cancelEntry);
    }
    const onExternalAbort = externalSignal
        ? () => triggerAbort(abortError(externalSignal.reason))
        : null;
    if (externalSignal && onExternalAbort) {
        externalSignal.addEventListener('abort', onExternalAbort, { once: true });
    }
    const timer = setTimeout(() => {
        timedOut = true;
        triggerAbort(timeoutError(timeout));
    }, timeout);

    try {
        let init;
        if (controller || rejectRedirects) {
            init = {};
            if (controller) init.signal = controller.signal;
            if (rejectRedirects) init.redirect = 'error';
        }
        const fetchPromise = fetch(target, init);
        fetchPromise.then((res) => {
            if (aborted) cancelBody(res?.body);
        }, () => {});
        const response = await raceAbort(fetchPromise);
        if (rejectRedirects) {
            const expectedUrl = target.href.split('#')[0];
            const redirected = Boolean(response.redirected)
                || response.type === 'opaqueredirect'
                || (response.status >= 300 && response.status < 400)
                || (Boolean(response.url) && response.url !== expectedUrl);
            if (redirected) {
                await cancelBody(response.body);
                const err = new Error('HTTP redirects are disallowed');
                err.runeRedirect = true;
                throw err;
            }
        }
        if (!response.ok) {
            await cancelBody(response.body);
            throw new Error(`HTTP ${response.status}`);
        }
        const declared = parseContentLength(response.headers);
        if (declared !== null && declared > cap) {
            const err = sizeLimitError(cap);
            await cancelBody(response.body);
            if (controller && !controller.signal.aborted) controller.abort(err);
            throw err;
        }
        const type = (response.headers?.get?.('content-type') || '').split(';')[0].trim().toLowerCase();
        const path = response.url ? new URL(response.url).pathname : '';
        let bytes;
        if (response.body && typeof response.body.getReader === 'function') {
            const reader = response.body.getReader();
            activeReader = reader;
            const chunks = [];
            let total = 0;
            let completed = false;
            try {
                while (true) {
                    const { done, value } = await raceAbort(reader.read());
                    if (done) {
                        completed = true;
                        break;
                    }
                    if (!value) continue;
                    const chunk = value instanceof Uint8Array
                        ? value
                        : ArrayBuffer.isView(value)
                            ? new Uint8Array(value.buffer, value.byteOffset, value.byteLength)
                            : new Uint8Array(value);
                    if (chunk.byteLength === 0) continue;
                    if (total + chunk.byteLength > cap) {
                        const err = sizeLimitError(cap);
                        if (controller && !controller.signal.aborted) controller.abort(err);
                        throw err;
                    }
                    chunks.push(chunk);
                    total += chunk.byteLength;
                }
            } finally {
                if (activeReader === reader) activeReader = null;
                if (!completed) {
                    try { await reader.cancel(); } catch {}
                }
                try { reader.releaseLock(); } catch {}
            }
            if (chunks.length === 0) {
                bytes = new Uint8Array(0);
            } else if (chunks.length === 1) {
                const only = chunks[0];
                bytes = only.byteOffset === 0 && only.byteLength === only.buffer.byteLength
                    ? only
                    : only.slice();
            } else {
                bytes = new Uint8Array(total);
                let offset = 0;
                for (const chunk of chunks) {
                    bytes.set(chunk, offset);
                    offset += chunk.byteLength;
                }
            }
        } else {
            const buf = await raceAbort(response.arrayBuffer());
            if (buf.byteLength > cap) {
                const err = sizeLimitError(cap);
                if (controller && !controller.signal.aborted) controller.abort(err);
                throw err;
            }
            bytes = new Uint8Array(buf);
        }
        return [type === 'image/svg+xml' || /\.svgz?$/i.test(path), type, bytes];
    } catch (err) {
        if (timedOut) throw timeoutError(timeout);
        throw err;
    } finally {
        clearTimeout(timer);
        if (externalSignal && onExternalAbort) {
            externalSignal.removeEventListener('abort', onExternalAbort);
        }
        if (cancelId && inFlightFetches.get(cancelId) === cancelEntry) {
            inFlightFetches.delete(cancelId);
        }
    }
}

// Like `fetchBytes`, refusing HTTP redirects (`redirect: 'error'` plus response URL guard) so a
// policy-validated URL cannot redirect to an unvalidated origin or private host.
export function fetchBytesStrict(
    url,
    maxBytes = DEFAULT_MAX_FETCH_BYTES,
    timeoutMs = DEFAULT_FETCH_TIMEOUT_MS,
    cancelId = 0,
    signal = undefined,
) {
    return fetchBytes(url, maxBytes, timeoutMs, cancelId, signal, true);
}
