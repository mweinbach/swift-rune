// Adapted from rune/src/platform/web/wasm_worker.test.mjs, MIT, copyright (c) 2026 Anomaly.
import assert from 'node:assert/strict';
import test from 'node:test';
import {
    WIRE_HEADER_BYTES,
    WIRE_KIND_REPLY_ERR,
    WIRE_KIND_REPLY_OK,
    WIRE_KIND_REQUEST,
    abortFetchHandle,
    buildWorkerScript,
    createRuneWasmWorkers,
    cancelTimer,
    decodeWireFrame,
    encodeWireFrame,
    fetchWasmModule,
    isValidExportName,
    isValidWasmBytes,
    postWorkerRequest,
    scheduleTimer,
    spawnWorker,
    terminateWorkerHandle,
} from '../../Sources/Rune/Resources/Web/rune-web-wasm-worker.mjs';

import { buildEchoXorWasm } from './worker-guest.mjs';

async function withGlobals(overrides, fn) {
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
    try {
        return await fn();
    } finally {
        for (const [key, desc] of saved.entries()) {
            if (desc === undefined) delete globalThis[key];
            else Object.defineProperty(globalThis, key, desc);
        }
    }
}

test('wire frame encode/decode round-trip and validation in JS', () => {
    const req = encodeWireFrame(WIRE_KIND_REQUEST, 11, new Uint8Array([1, 2, 3, 4]));
    assert.equal(req.byteLength, WIRE_HEADER_BYTES + 4);
    const dec = decodeWireFrame(req, 16);
    assert.equal(dec.ok, true);
    assert.equal(dec.kind, WIRE_KIND_REQUEST);
    assert.equal(dec.requestId, 11);
    assert.deepEqual([...dec.payload], [1, 2, 3, 4]);

    // Rejects zero request id, bad magic, oversized payload, length mismatch.
    assert.throws(() => encodeWireFrame(WIRE_KIND_REQUEST, 0, new Uint8Array([1])), RangeError);
    assert.equal(decodeWireFrame(new Uint8Array(8), 16).error, 'too_short');
    const badMagic = req.slice();
    badMagic[0] = 0;
    assert.equal(decodeWireFrame(badMagic, 16).error, 'bad_magic');
    assert.equal(decodeWireFrame(req, 3).error, 'payload_too_large');
    assert.equal(decodeWireFrame(req.subarray(0, req.byteLength - 1), 16).error, 'length_mismatch');
});

test('buildWorkerScript validates export names against injection and invalid identifiers', () => {
    assert.equal(isValidExportName('alloc_input'), true);
    assert.equal(isValidExportName('$run_1'), true);
    assert.equal(isValidExportName('1bad'), false);
    assert.equal(isValidExportName('run; globalThis.pwn = 1'), false);

    assert.throws(() => buildWorkerScript({
        alloc: 'alloc_input',
        call: 'run(); evil()',
        outPtr: 'out_ptr',
        memory: 'memory',
        maxInputBytes: 64,
        maxOutputBytes: 64,
    }));
});

test('generated worker script executes real WebAssembly module over RW01 binary frames', async () => {
    const wasm = buildEchoXorWasm();
    assert.equal(isValidWasmBytes(wasm, 4096), true);

    const script = buildWorkerScript({
        alloc: 'alloc_input',
        call: 'run',
        outPtr: 'out_ptr',
        memory: 'memory',
        maxInputBytes: 64,
        maxOutputBytes: 64,
    });

    const posted = [];
    const fakeSelf = {
        onmessage: null,
        postMessage(msg, transfer) {
            posted.push({ msg, transfer });
        },
    };
    const initWorker = new Function('self', script);
    initWorker(fakeSelf);
    assert.equal(typeof fakeSelf.onmessage, 'function');

    // 1. Instantiate wasm inside worker.
    await fakeSelf.onmessage({ data: { kind: 'init', wasm: wasm.slice().buffer } });
    assert.deepEqual(posted.shift().msg, { kind: 'ready' });

    // 2. Valid request executes guest, XORs ASCII case, returns transferable RW01 ReplyOk.
    const req1 = encodeWireFrame(WIRE_KIND_REQUEST, 1, new TextEncoder().encode('AbC'));
    await fakeSelf.onmessage({ data: { kind: 'req', frame: req1.buffer } });
    const res1 = posted.shift();
    assert.equal(res1.msg.kind, 'res');
    assert.ok(res1.msg.frame instanceof ArrayBuffer);
    assert.equal(res1.transfer[0], res1.msg.frame);
    const dec1 = decodeWireFrame(new Uint8Array(res1.msg.frame), 64);
    assert.equal(dec1.ok, true);
    assert.equal(dec1.kind, WIRE_KIND_REPLY_OK);
    assert.equal(dec1.requestId, 1);
    assert.equal(new TextDecoder().decode(dec1.payload), 'aBc');

    // 3. Output exceeding maxOutputBytes (4096 > 64) returns non-fatal ReplyErr.
    const reqBigOut = encodeWireFrame(WIRE_KIND_REQUEST, 2, new Uint8Array([0xfe]));
    await fakeSelf.onmessage({ data: { kind: 'req', frame: reqBigOut.buffer } });
    const resBigOut = posted.shift();
    assert.equal(Boolean(resBigOut.msg.fatal), false);
    const decBigOut = decodeWireFrame(new Uint8Array(resBigOut.msg.frame), 64);
    assert.equal(decBigOut.ok, true);
    assert.equal(decBigOut.kind, WIRE_KIND_REPLY_ERR);
    assert.equal(decBigOut.requestId, 2);

    // 4. Guest trap returns fatal ReplyErr and invalidates instance so subsequent calls also signal fatal.
    const reqTrap = encodeWireFrame(WIRE_KIND_REQUEST, 3, new Uint8Array([0xff]));
    await fakeSelf.onmessage({ data: { kind: 'req', frame: reqTrap.buffer } });
    const resTrap = posted.shift();
    assert.equal(resTrap.msg.fatal, true);
    const decTrap = decodeWireFrame(new Uint8Array(resTrap.msg.frame), 64);
    assert.equal(decTrap.kind, WIRE_KIND_REPLY_ERR);
    assert.equal(decTrap.requestId, 3);

    const reqAfterTrap = encodeWireFrame(WIRE_KIND_REQUEST, 4, new TextEncoder().encode('ok'));
    await fakeSelf.onmessage({ data: { kind: 'req', frame: reqAfterTrap.buffer } });
    const resAfterTrap = posted.shift();
    assert.equal(resAfterTrap.msg.fatal, true);
    const decAfterTrap = decodeWireFrame(new Uint8Array(resAfterTrap.msg.frame), 64);
    assert.equal(decAfterTrap.kind, WIRE_KIND_REPLY_ERR);
    assert.equal(decAfterTrap.requestId, 4);

    // 5. Missing required export emits init_err.
    const emptyWasm = new Uint8Array([0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00]);
    await fakeSelf.onmessage({ data: { kind: 'init', wasm: emptyWasm.buffer } });
    assert.deepEqual(posted.shift().msg, { kind: 'init_err' });
});

test('spawnWorker creates and revokes Blob URL cleanly on terminate and failure', async () => {
    const wasm = buildEchoXorWasm();
    const createdUrls = [];
    const revokedUrls = [];
    const workers = [];

    class FakeWorker {
        constructor(url) {
            this.url = url;
            this.messages = [];
            this.terminated = false;
            this.onmessage = null;
            this.onerror = null;
            workers.push(this);
        }
        postMessage(msg, transfer) {
            this.messages.push({ msg, transfer });
        }
        terminate() {
            this.terminated = true;
        }
    }

    const fakeUrl = {
        createObjectURL(blob) {
            const url = `blob:rune-test/${createdUrls.length + 1}`;
            createdUrls.push({ url, blob });
            return url;
        },
        revokeObjectURL(url) {
            revokedUrls.push(url);
        },
    };

    await withGlobals({ Worker: FakeWorker, URL: fakeUrl }, async () => {
        let readyCount = 0;
        let errCount = 0;
        const replies = [];
        const handle = spawnWorker(
            wasm,
            'alloc_input',
            'run',
            'out_ptr',
            'memory',
            64,
            64,
            () => { readyCount += 1; },
            () => {},
            (bytes, fatal) => { replies.push({ bytes, fatal }); },
            () => { errCount += 1; },
        );
        assert.ok(handle);
        assert.equal(createdUrls.length, 1);
        assert.equal(workers.length, 1);
        assert.equal(workers[0].messages[0].msg.kind, 'init');
        assert.equal(workers[0].messages[0].transfer[0], workers[0].messages[0].msg.wasm);

        workers[0].onmessage({ data: { kind: 'ready' } });
        assert.equal(readyCount, 1);

        const reqFrame = encodeWireFrame(WIRE_KIND_REQUEST, 5, new Uint8Array([9, 8]));
        assert.equal(postWorkerRequest(handle, reqFrame), true);
        assert.equal(workers[0].messages[1].msg.kind, 'req');
        assert.equal(workers[0].messages[1].transfer[0], workers[0].messages[1].msg.frame);

        const repFrame = encodeWireFrame(WIRE_KIND_REPLY_OK, 5, new Uint8Array([7]));
        workers[0].onmessage({ data: { kind: 'res', frame: repFrame.buffer } });
        assert.equal(replies.length, 1);
        assert.equal(replies[0].fatal, false);
        assert.equal(decodeWireFrame(replies[0].bytes, 64).requestId, 5);

        const fatalFrame = encodeWireFrame(WIRE_KIND_REPLY_ERR, 6, new Uint8Array(0));
        workers[0].onmessage({ data: { kind: 'res', frame: fatalFrame.buffer, fatal: true } });
        assert.equal(replies.length, 2);
        assert.equal(replies[1].fatal, true);
        assert.equal(decodeWireFrame(replies[1].bytes, 64).requestId, 6);

        // Terminate is idempotent, detaches listeners, terminates Worker, and revokes Blob URL once.
        terminateWorkerHandle(handle);
        terminateWorkerHandle(handle);
        assert.equal(workers[0].terminated, true);
        assert.equal(workers[0].onmessage, null);
        assert.equal(workers[0].onerror, null);
        assert.deepEqual(revokedUrls, ['blob:rune-test/1']);
        assert.equal(postWorkerRequest(handle, reqFrame), false);
        assert.equal(errCount, 0);

        // If postMessage throws during init, Blob URL is revoked immediately and worker terminated.
        class ThrowingWorker extends FakeWorker {
            postMessage() { throw new Error('transfer failed'); }
        }
        await withGlobals({ Worker: ThrowingWorker }, () => {
            const failed = spawnWorker(wasm, 'alloc_input', 'run', 'out_ptr', 'memory', 64, 64);
            assert.equal(failed, null);
            assert.equal(workers[1].terminated, true);
            assert.deepEqual(revokedUrls, ['blob:rune-test/1', 'blob:rune-test/2']);
        });
    });
});

test('fetchWasmModule enforces HTML rejection, byte caps, \\0asm magic, and abort cleanup', async () => {
    const validWasm = buildEchoXorWasm();

    // 1. Valid streaming wasm fetch succeeds.
    await withGlobals({
        fetch: async () => ({
            ok: true,
            headers: new Headers({ 'content-type': 'application/wasm', 'content-length': String(validWasm.byteLength) }),
            body: new ReadableStream({
                start(ctrl) {
                    ctrl.enqueue(validWasm.subarray(0, 12));
                    ctrl.enqueue(validWasm.subarray(12));
                    ctrl.close();
                },
            }),
        }),
    }, async () => {
        let got = undefined;
        const h = fetchWasmModule('mod.wasm', 4096, 5000, (b) => { got = b; });
        await h.promise;
        assert.ok(got instanceof Uint8Array);
        assert.deepEqual([...got], [...validWasm]);
    });

    // 2. HTML SPA fallback is rejected even with HTTP 200.
    await withGlobals({
        fetch: async () => ({
            ok: true,
            headers: new Headers({ 'content-type': 'text/html; charset=utf-8' }),
            body: null,
            async arrayBuffer() { return validWasm.slice().buffer; },
        }),
    }, async () => {
        let got = undefined;
        const h = fetchWasmModule('mod.wasm', 4096, 5000, (b) => { got = b; });
        await h.promise;
        assert.equal(got, null);
    });

    // 3a. Oversized Content-Length rejects before reading body or buffering ArrayBuffer.
    let bodyCancelledOnHeader = false;
    let bodyReadCalled = false;
    let arrayBufferCalled = false;
    let abortedOnHeader = false;
    await withGlobals({
        fetch: async (_url, init) => {
            init.signal.addEventListener('abort', () => { abortedOnHeader = true; });
            return {
                ok: true,
                headers: new Headers({ 'content-type': 'application/wasm', 'content-length': '99999999' }),
                body: {
                    cancel() { bodyCancelledOnHeader = true; return Promise.resolve(); },
                    getReader() { bodyReadCalled = true; throw new Error('must not read body'); },
                },
                async arrayBuffer() { arrayBufferCalled = true; throw new Error('must not buffer'); },
            };
        },
    }, async () => {
        let got = undefined;
        const h = fetchWasmModule('huge.wasm', 1024, 5000, (b) => { got = b; });
        await h.promise;
        assert.equal(got, null);
        assert.equal(bodyReadCalled, false);
        assert.equal(arrayBufferCalled, false);
        assert.equal(bodyCancelledOnHeader, true);
        assert.equal(abortedOnHeader, true);
    });

    // 3b. Streaming chunk overflow cancels reader BEFORE invoking onDone(null).
    let readerCancelled = false;
    let cancelledBeforeDone = false;
    await withGlobals({
        fetch: async () => ({
            ok: true,
            headers: new Headers({ 'content-type': 'application/wasm' }),
            body: {
                getReader() {
                    let sent = 0;
                    return {
                        async read() {
                            sent += 1;
                            if (sent <= 3) return { done: false, value: new Uint8Array(10) };
                            return { done: true, value: undefined };
                        },
                        async cancel() { readerCancelled = true; },
                        releaseLock() {},
                    };
                },
            },
        }),
    }, async () => {
        let got = undefined;
        const h = fetchWasmModule('mod.wasm', 16, 5000, (b) => {
            got = b;
            cancelledBeforeDone = readerCancelled;
        });
        await h.promise;
        assert.equal(got, null);
        assert.equal(readerCancelled, true);
        assert.equal(cancelledBeforeDone, true);
    });

    // 3c. Non-streaming blob() fallback checks blob.size BEFORE allocating ArrayBuffer.
    let smallBlobArrayBufferCalled = false;
    await withGlobals({
        fetch: async () => ({
            ok: true,
            headers: new Headers({ 'content-type': 'application/wasm' }),
            body: null,
            async blob() {
                return {
                    size: validWasm.byteLength,
                    async arrayBuffer() {
                        smallBlobArrayBufferCalled = true;
                        return validWasm.slice().buffer;
                    },
                };
            },
            async arrayBuffer() { throw new Error('must prefer blob() over response.arrayBuffer()'); },
        }),
    }, async () => {
        let got = undefined;
        const h = fetchWasmModule('blob-ok.wasm', 4096, 5000, (b) => { got = b; });
        await h.promise;
        assert.equal(smallBlobArrayBufferCalled, true);
        assert.ok(got instanceof Uint8Array);
        assert.deepEqual([...got], [...validWasm]);
        assert.equal(h.error, null);
    });

    let bigBlobArrayBufferCalled = false;
    let bigRespArrayBufferCalled = false;
    await withGlobals({
        fetch: async () => ({
            ok: true,
            headers: new Headers({ 'content-type': 'application/wasm' }),
            body: null,
            async blob() {
                return {
                    size: 32,
                    async arrayBuffer() {
                        bigBlobArrayBufferCalled = true;
                        throw new Error('must not allocate ArrayBuffer for oversized blob');
                    },
                };
            },
            async arrayBuffer() {
                bigRespArrayBufferCalled = true;
                throw new Error('must not buffer response directly');
            },
        }),
    }, async () => {
        let got = undefined;
        const h = fetchWasmModule('blob-huge.wasm', 16, 5000, (b) => { got = b; });
        await h.promise;
        assert.equal(got, null);
        assert.equal(bigBlobArrayBufferCalled, false);
        assert.equal(bigRespArrayBufferCalled, false);
        assert.match(h.error?.message ?? '', /exceeds max_wasm_bytes/);
    });

    // 3d. Non-streaming response without body.getReader, blob(), or Content-Length fails closed.
    let unboundedArrayBufferCalled = false;
    let unboundedAborted = false;
    await withGlobals({
        fetch: async (_url, init) => {
            init.signal.addEventListener('abort', () => { unboundedAborted = true; });
            return {
                ok: true,
                headers: new Headers({ 'content-type': 'application/wasm' }),
                body: null,
                async arrayBuffer() {
                    unboundedArrayBufferCalled = true;
                    throw new Error('must not buffer unbounded response');
                },
            };
        },
    }, async () => {
        let got = undefined;
        const h = fetchWasmModule('unbounded.wasm', 16, 5000, (b) => { got = b; });
        await h.promise;
        assert.equal(got, null);
        assert.equal(unboundedArrayBufferCalled, false);
        assert.equal(unboundedAborted, true);
        assert.match(h.error?.message ?? '', /unbounded non-streaming/);
    });

    // 3e. Non-streaming response with valid Content-Length <= cap still rejects oversized buffer.
    await withGlobals({
        fetch: async () => ({
            ok: true,
            headers: new Headers({ 'content-type': 'application/wasm', 'content-length': '16' }),
            body: null,
            async arrayBuffer() {
                const oversized = new Uint8Array(32);
                oversized.set([0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00]);
                return oversized.buffer;
            },
        }),
    }, async () => {
        let got = undefined;
        const h = fetchWasmModule('lying-length.wasm', 16, 5000, (b) => { got = b; });
        await h.promise;
        assert.equal(got, null);
        assert.match(h.error?.message ?? '', /exceeds max_wasm_bytes/);
    });

    // 4. Non-wasm bytes rejected.
    let badMagicRead = false;
    await withGlobals({
        fetch: async () => ({
            ok: true,
            headers: new Headers({ 'content-type': 'application/octet-stream', 'content-length': '8' }),
            body: null,
            async arrayBuffer() {
                badMagicRead = true;
                return new Uint8Array([1, 2, 3, 4, 5, 6, 7, 8]).buffer;
            },
        }),
    }, async () => {
        let got = undefined;
        const h = fetchWasmModule('mod.wasm', 4096, 5000, (b) => { got = b; });
        await h.promise;
        assert.equal(badMagicRead, true);
        assert.equal(got, null);
    });

    // 5. Explicit abort prevents onDone callback and signals AbortController.
    let signalAborted = false;
    await withGlobals({
        fetch: (_url, init) => new Promise((_resolve, reject) => {
            init.signal.addEventListener('abort', () => {
                signalAborted = true;
                reject(new Error('aborted'));
            });
        }),
    }, async () => {
        let called = false;
        const h = fetchWasmModule('slow.wasm', 4096, 5000, () => { called = true; });
        abortFetchHandle(h);
        await h.promise;
        assert.equal(signalAborted, true);
        assert.equal(called, false);
    });

    // 6. scheduleTimer and cancelTimer clean up timers without firing cancelled callbacks.
    let fired = false;
    const tid = scheduleTimer(50, () => { fired = true; });
    assert.ok(tid >= 0);
    cancelTimer(tid);
    await new Promise((r) => setTimeout(r, 70));
    assert.equal(fired, false);
});
test('reactor bridge isolates hosts, re-arms a single deadline and survives memory growth', async () => {
    const commands = [], events = [], workers = [], timers = new Map();
    const guest = buildEchoXorWasm();
    const encoder = new TextEncoder();
    const names = encoder.encode('alloc_input\0run\0out_ptr\0memory');
    const address = 16;
    let nextTimer = 0, disposed = 0;
    const memory = new WebAssembly.Memory({initial:1});
    class FakeWorker {
        messages = [];
        constructor() { workers.push(this); }
        postMessage(data) { this.messages.push(data); }
        terminate() { this.stopped = true; }
    }
    const api = {
        memory,
        rune_web_buffer(length) {
            if (length) memory.grow(1);
            return address;
        },
        rune_web_worker_next() {
            if (!commands.length) return 0;
            const [kind, host, token, arg1 = 0, arg2 = 0, meta = [], data = []] = commands.shift();
            const view = new DataView(memory.buffer, address);
            [kind,host,token,arg1,arg2,meta.length].forEach((word, i) => view.setUint32(i*4, word, true));
            const payload = new Uint8Array(memory.buffer, address + 24);
            payload.set(meta);
            payload.set(data, meta.length);
            return 24 + meta.length + data.length;
        },
        rune_web_worker_event(host, code, token, length) {
            const data = new Uint8Array(memory.buffer, address, length).slice();
            events.push({host, code, token, data});
            if (code === 2) {
                commands.push([5, host, 2, token, 0, [], encodeWireFrame(WIRE_KIND_REQUEST, 2, new Uint8Array([host]))]);
                commands.push([6, host, 2, 23, token]);
            }
        },
        rune_web_worker_dispose() { disposed++; },
    };
    await withGlobals({
        Worker: FakeWorker,
        setTimeout(callback, delay) { timers.set(++nextTimer, {callback, delay}); return nextTimer; },
        clearTimeout(id) { timers.delete(id); },
    }, async () => {
        const loader = createRuneWasmWorkers(api);
        commands.push([3, 11, 1, 64, 64, names, guest], [6, 11, 1, 150, 1]);
        commands.push([3, 22, 1, 64, 64, names, guest], [6, 22, 1, 150, 1]);
        loader.drain();
        assert.equal(workers.length, 2);
        assert.equal(timers.size, 2);
        for (const instance of workers) {
            assert.deepEqual(new Uint8Array(instance.messages[0].wasm), guest);
            instance.onmessage({data:{kind:'ready'}});
        }
        assert.deepEqual([...timers.values()].map(item => item.delay), [23, 23]);
        assert.deepEqual(events.map(e => [e.host, e.code]), [[11, 2], [22, 2]]);
        assert.deepEqual(workers.map(w => new Uint8Array(w.messages[1].frame)[16]), [11, 22]);
        const reply = encodeWireFrame(WIRE_KIND_REPLY_OK, 2, new Uint8Array([99]));
        workers[1].onmessage({data:{kind:'res', frame:reply.buffer, fatal:false}});
        assert.deepEqual(events.at(-1), {host:22, code:7, token:1, data:reply});
        commands.push([8, 22, 0], [4, 11, 1]);
        loader.drain();
        assert.equal(timers.size, 0);
        assert.equal(workers[0].stopped, true);
        assert.equal(workers[1].stopped, undefined);
        commands.push([5, 22, 3, 777, 0, [], reply]);
        loader.drain();
        assert.deepEqual(events.at(-1), {host:22, code:6, token:3, data:new Uint8Array()});
        loader.dispose();
        loader.dispose();
        assert.equal(disposed, 1);
        assert.equal(workers[1].stopped, true);
        assert.equal(workers[1].onmessage, null);
    });
});
