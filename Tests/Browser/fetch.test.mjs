// Fetch tests from rune-image/src/from_url.test.mjs (MIT, Copyright (c) 2026 Anomaly)
import assert from 'node:assert/strict';
import test from 'node:test';

import { cancelFetch, fetchBytes, fetchBytesStrict } from '../../Sources/Rune/Resources/Web/rune-web-fetch.mjs';

function withGlobals(overrides, fn) {
    const saved = new Map();
    for (const [key, value] of Object.entries(overrides)) {
        saved.set(key, Object.getOwnPropertyDescriptor(globalThis, key));
        if (value === undefined) {
            delete globalThis[key];
        } else {
            Object.defineProperty(globalThis, key, {
                value,
                configurable: true,
                writable: true,
            });
        }
    }
    return Promise.resolve()
        .then(fn)
        .finally(() => {
            for (const [key, desc] of saved.entries()) {
                if (desc === undefined) delete globalThis[key];
                else Object.defineProperty(globalThis, key, desc);
            }
        });
}


function makeStreamResponse({
    ok = true,
    status = 200,
    headers = {},
    url = 'https://example.test/assets/photo.png',
    chunks = [],
    stallAfter = -1,
} = {}) {
    const headerMap = new Map(Object.entries(headers).map(([k, v]) => [k.toLowerCase(), String(v)]));
    let getReaderCalls = 0;
    let bodyCancelCalls = 0;
    let readerCancelCalls = 0;
    let pulledChunks = 0;
    let lockReleased = false;

    const body = {
        async cancel() {
            bodyCancelCalls += 1;
        },
        getReader() {
            getReaderCalls += 1;
            let index = 0;
            let cancelled = false;
            return {
                async read() {
                    if (cancelled) return { done: true, value: undefined };
                    if (stallAfter >= 0 && index === stallAfter) {
                        return new Promise(() => {});
                    }
                    if (index >= chunks.length) return { done: true, value: undefined };
                    const value = chunks[index++];
                    pulledChunks += 1;
                    return { done: false, value };
                },
                async cancel() {
                    cancelled = true;
                    readerCancelCalls += 1;
                },
                releaseLock() {
                    lockReleased = true;
                },
            };
        },
    };

    return {
        response: {
            ok,
            status,
            url,
            headers: { get: (name) => headerMap.get(name.toLowerCase()) ?? null },
            body,
            async arrayBuffer() {
                throw new Error('arrayBuffer must not be called when streaming body is present');
            },
        },
        stats: () => ({ getReaderCalls, bodyCancelCalls, readerCancelCalls, pulledChunks, lockReleased }),
    };
}

test('fetchBytes streams multi-chunk responses, detects SVG, and enforces exact byte-cap boundary', async () => {
    const calls = [];
    await withGlobals({
        document: { baseURI: 'https://example.test/app/' },
        fetch: async (target, init) => {
            calls.push({ href: target.href, signal: init?.signal });
            if (target.pathname.endsWith('.svg')) {
                return makeStreamResponse({
                    url: target.href,
                    headers: { 'content-type': 'image/svg+xml; charset=utf-8', 'content-length': '6' },
                    chunks: [new Uint8Array([60, 115, 118]), new Uint8Array([103, 47, 62])],
                }).response;
            }
            return makeStreamResponse({
                url: target.href,
                headers: { 'content-type': 'image/png', 'content-length': '4' },
                chunks: [new Uint8Array([1, 2]), new Uint8Array([3, 4])],
            }).response;
        },
    }, async () => {
        const [isSvg, mime, bytes] = await fetchBytes('icons/logo.svg', 6, 5000);
        assert.equal(isSvg, true);
        assert.equal(mime, 'image/svg+xml');
        assert.deepEqual([...bytes], [60, 115, 118, 103, 47, 62]);
        assert.equal(calls[0].href, 'https://example.test/app/icons/logo.svg');
        assert.ok(calls[0].signal instanceof AbortSignal);

        const [isSvg2, mime2, bytes2] = await fetchBytes('photo.png', 4, 5000);
        assert.equal(isSvg2, false);
        assert.equal(mime2, 'image/png');
        assert.deepEqual([...bytes2], [1, 2, 3, 4]);
    });
});

test('fetchBytes rejects Content-Length over maxBytes before reading body and aborts controller', async () => {
    let seenSignal = null;
    const mock = makeStreamResponse({
        headers: { 'content-type': 'image/png', 'content-length': '1025' },
        chunks: [new Uint8Array(1025)],
    });

    await withGlobals({
        document: { baseURI: 'https://example.test/' },
        fetch: async (_target, init) => {
            seenSignal = init?.signal;
            return mock.response;
        },
    }, async () => {
        await assert.rejects(
            () => fetchBytes('big.png', 1024, 5000),
            (err) => err.runeLimit === true && /1024 bytes/.test(err.message),
        );
        const s = mock.stats();
        assert.equal(s.getReaderCalls, 0, 'body reader must not be opened when Content-Length exceeds cap');
        assert.equal(s.bodyCancelCalls, 1, 'oversized response body must be cancelled');
        assert.equal(seenSignal.aborted, true, 'AbortController must abort on Content-Length rejection');
    });
});

test('fetchBytes aborts chunked stream without Content-Length as soon as cumulative bytes exceed maxBytes', async () => {
    let seenSignal = null;
    const mock = makeStreamResponse({
        headers: { 'content-type': 'image/webp' },
        chunks: [
            new Uint8Array([1, 2, 3, 4]),
            new Uint8Array([5, 6, 7, 8]),
            new Uint8Array([9, 10, 11]),
            new Uint8Array([12, 13, 14, 15]),
        ],
    });

    await withGlobals({
        document: { baseURI: 'https://example.test/' },
        fetch: async (_target, init) => {
            seenSignal = init?.signal;
            return mock.response;
        },
    }, async () => {
        await assert.rejects(
            () => fetchBytes('chunked.webp', 10, 5000),
            (err) => err.runeLimit === true && /10 bytes/.test(err.message),
        );
        const s = mock.stats();
        assert.equal(s.pulledChunks, 3, 'must stop immediately on the overflowing chunk without reading chunk 4');
        assert.equal(s.readerCancelCalls, 1, 'reader must be cancelled on overflow');
        assert.equal(s.lockReleased, true, 'reader lock must be released');
        assert.equal(seenSignal.aborted, true, 'AbortController must abort on stream overflow');
    });
});

test('fetchBytes enforces streaming byte cap even when Content-Length lies with a smaller value', async () => {
    const mock = makeStreamResponse({
        headers: { 'content-type': 'image/png', 'content-length': '4' },
        chunks: [new Uint8Array(6), new Uint8Array(6)],
    });

    await withGlobals({
        document: { baseURI: 'https://example.test/' },
        fetch: async () => mock.response,
    }, async () => {
        await assert.rejects(
            () => fetchBytes('lied.png', 10, 5000),
            (err) => err.runeLimit === true && /10 bytes/.test(err.message),
        );
        assert.equal(mock.stats().readerCancelCalls, 1);
    });
});

test('fetchBytes rejects stalled headers and stalled streams on timeout and cleans up timer', async () => {
    // 1. Stalled fetch() waiting for headers.
    let headerSignal = null;
    await withGlobals({
        document: { baseURI: 'https://example.test/' },
        fetch: (_target, init) => {
            headerSignal = init?.signal;
            return new Promise((_resolve, reject) => {
                init?.signal?.addEventListener('abort', () => reject(init.signal.reason), { once: true });
            });
        },
    }, async () => {
        await assert.rejects(
            () => fetchBytes('hang-headers.png', 1024, 25),
            (err) => err.name === 'TimeoutError' && /timed out/.test(err.message),
        );
        assert.equal(headerSignal.aborted, true);
    });

    // 2. Stalled stream mid-body.
    let bodySignal = null;
    const stalled = makeStreamResponse({
        headers: { 'content-type': 'image/png' },
        chunks: [new Uint8Array([1, 2]), new Uint8Array([3, 4])],
        stallAfter: 1,
    });
    await withGlobals({
        document: { baseURI: 'https://example.test/' },
        fetch: async (_target, init) => {
            bodySignal = init?.signal;
            return stalled.response;
        },
    }, async () => {
        await assert.rejects(
            () => fetchBytes('hang-body.png', 1024, 25),
            (err) => err.name === 'TimeoutError' && /timed out/.test(err.message),
        );
        assert.equal(bodySignal.aborted, true);
        assert.ok(stalled.stats().readerCancelCalls >= 1);
        assert.equal(stalled.stats().lockReleased, true);
    });
});

test('cancelFetch and external AbortSignal abort in-flight fetches and prevent starting pre-aborted fetches', async () => {
    // 1. cancelFetch(cancelId) aborts an in-flight fetch (mirrors State::drop on wasm32).
    let seenSignal = null;
    await withGlobals({
        document: { baseURI: 'https://example.test/' },
        fetch: (_target, init) => {
            seenSignal = init?.signal;
            return new Promise((_resolve, reject) => {
                init?.signal?.addEventListener('abort', () => reject(init.signal.reason), { once: true });
            });
        },
    }, async () => {
        const promise = fetchBytes('cancelled.png', 1024, 5000, 42);
        cancelFetch(42);
        cancelFetch(42); // idempotent second call
        await assert.rejects(() => promise, (err) => err.name === 'AbortError');
        assert.equal(seenSignal.aborted, true);
    });

    // 2. Pre-aborted external AbortSignal never invokes fetch.
    let fetchCalls = 0;
    const preAborted = new AbortController();
    preAborted.abort(new Error('caller gone'));
    await withGlobals({
        document: { baseURI: 'https://example.test/' },
        fetch: async () => {
            fetchCalls += 1;
            return makeStreamResponse().response;
        },
    }, async () => {
        await assert.rejects(
            () => fetchBytes('never.png', 1024, 5000, 0, preAborted.signal),
            /caller gone/,
        );
        assert.equal(fetchCalls, 0);
    });

    // 3. External AbortSignal aborting mid-flight cancels fetch.
    const ext = new AbortController();
    let midSignal = null;
    await withGlobals({
        document: { baseURI: 'https://example.test/' },
        fetch: (_target, init) => {
            midSignal = init?.signal;
            return new Promise(() => {});
        },
    }, async () => {
        const promise = fetchBytes('ext-cancel.png', 1024, 5000, 0, ext.signal);
        ext.abort();
        await assert.rejects(() => promise, (err) => err.name === 'AbortError');
        assert.equal(midSignal.aborted, true);
    });
});

test('fetchBytes cancels non-OK response bodies and rejects invalid cap/timeout arguments', async () => {
    const mock = makeStreamResponse({ ok: false, status: 404 });
    await withGlobals({
        document: { baseURI: 'https://example.test/' },
        fetch: async () => mock.response,
    }, async () => {
        await assert.rejects(() => fetchBytes('missing.png', 1024, 5000), /HTTP 404/);
        assert.equal(mock.stats().bodyCancelCalls, 1);
        await assert.rejects(() => fetchBytes('a.png', Number.NaN, 5000), RangeError);
        await assert.rejects(() => fetchBytes('a.png', -1, 5000), RangeError);
        await assert.rejects(() => fetchBytes('a.png', 1024, 0), RangeError);
        await assert.rejects(() => fetchBytes('a.png', 1024, Number.POSITIVE_INFINITY), RangeError);
    });
});

test('fetchBytesStrict enforces redirect: error and rejects redirected responses', async () => {
    const seenInits = [];
    await withGlobals({
        document: { baseURI: 'https://example.test/app/' },
        fetch: async (target, init) => {
            seenInits.push(init);
            if (target.pathname.endsWith('/ok.json')) {
                return makeStreamResponse({
                    url: target.href.split('#')[0],
                    headers: { 'content-type': 'application/json', 'content-length': '2' },
                    chunks: [new Uint8Array([123, 125])],
                }).response;
            }
            const mock = makeStreamResponse({
                url: 'https://169.254.169.254/latest/meta-data/',
                headers: { 'content-type': 'application/json' },
                chunks: [new Uint8Array([123, 125])],
            });
            mock.response.redirected = true;
            return mock.response;
        },
    }, async () => {
        const [, , bytes] = await fetchBytesStrict('ok.json', 1024, 5000);
        assert.deepEqual([...bytes], [123, 125]);
        assert.equal(seenInits[0]?.redirect, 'error');

        const [, , fragBytes] = await fetchBytesStrict('ok.json#section', 1024, 5000);
        assert.deepEqual([...fragBytes], [123, 125]);
        assert.equal(seenInits[1]?.redirect, 'error');

        await assert.rejects(
            () => fetchBytesStrict('redirect.json', 1024, 5000),
            (err) => err.runeRedirect === true && /redirects are disallowed/.test(err.message),
        );
        assert.equal(seenInits[2]?.redirect, 'error');
    });
});
