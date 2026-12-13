import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import test from 'node:test';
import { inflateRawSync } from 'node:zlib';
import { createRuneMathLoader } from '../../Sources/Rune/Resources/Web/rune-web-math.mjs';
import { installRuneMathWorker } from '../../Sources/Rune/Resources/Web/rune-web-math-worker.mjs';

const compressedGuest = new URL('../../Sources/RuneKit/Resources/Math/ratex-math.wasm.deflate', import.meta.url);
const encoder = new TextEncoder();

test('guest and font pack match the upstream math resource digests', async () => {
    const fonts = new URL('./katex-fonts.pack.deflate', compressedGuest);
    const digest = async url => createHash('sha256').update(await readFile(url)).digest('hex');
    assert.equal(await digest(compressedGuest), '8167e4645ef3dd936699b69bed0cb9d3765a9e3dd8cc0c59e6700c02ff6eea4d');
    assert.equal(await digest(fonts), 'b6b5322233648fdfc75db5ba09ce653db71a6cc2bcaf00928eb1bcee4ec84d29');
});

test('the bundled import-free guest renders a bounded RM01 list and rejects oversized TeX', async () => {
    const wasm = inflateRawSync(await readFile(compressedGuest));
    const module = await WebAssembly.compile(wasm);
    assert.deepEqual(WebAssembly.Module.imports(module), []);
    const replies = [];
    const port = {postMessage(message, transfer) { replies.push(structuredClone(message, {transfer})); }};
    installRuneMathWorker(port);
    await port.onmessage({data: {kind:'init', wasm}});
    assert.deepEqual(replies.shift(), {kind:'ready'});
    await port.onmessage({data: {kind:'eval', id:4n, tex:encoder.encode('x^2').buffer}});
    const answer = replies.shift();
    assert.equal(answer.kind, 'answer');
    assert.equal(answer.id, 4n);
    assert.ok(answer.bytes.byteLength > 20 && answer.bytes.byteLength <= 1024 * 1024);
    assert.equal(new TextDecoder().decode(answer.bytes.slice(0, 4)), 'RM01');
    await port.onmessage({data: {kind:'eval', id:5n, tex:new ArrayBuffer(16 * 1024 + 1)}});
    assert.deepEqual(replies.shift(), {kind:'answer', id:5n, bytes:null});
    await port.onmessage({data: {kind:'init', wasm:new ArrayBuffer(4)}});
    assert.deepEqual(replies.shift(), {kind:'initFailed'});
});

function fixture() {
    const memory = new WebAssembly.Memory({initial:2});
    const requests = [], events = [], workers = [];
    let disposed = 0;
    const address = 32;
    const exports = {
        memory,
        rune_web_buffer() { return address; },
        rune_web_math_next() {
            if (!requests.length) return 0;
            const [kind, worker, attempt, delay, bytes = []] = requests.shift();
            const packet = new DataView(memory.buffer, address);
            packet.setUint32(0, kind, true);
            packet.setBigUint64(4, worker, true);
            packet.setBigUint64(12, attempt, true);
            packet.setUint32(20, delay, true);
            new Uint8Array(memory.buffer, address + 24, bytes.length).set(bytes);
            return 24 + bytes.length;
        },
        rune_web_math_event(code, token, count) {
            events.push([code, token, Array.from(new Uint8Array(memory.buffer, address, count))]);
        },
        rune_web_math_dispose() { disposed++; }
    };
    function makeWorker() {
        const worker = {
            sent: [], dead:false,
            postMessage(message, transfer) { this.sent.push(structuredClone(message, {transfer})); },
            terminate() { this.dead = true; }
        };
        workers.push(worker);
        return worker;
    }
    return {exports, requests, events, workers, makeWorker, get disposals() { return disposed; }};
}

test('the service shares no memory with the guest and fences replaced workers and disposed reactors', () => {
    const f = fixture();
    const service = createRuneMathLoader(f.exports, f.makeWorker);
    try {
        const first = 0xdeadbeef12345678n, job = first + 1n, second = first + 2n;
        f.requests.push([1, first, 0n, 0, [1, 2, 3]], [4, 0n, first, 5000]);
        service.drain();
        const original = f.workers[0];
        const oldHandler = original.onmessage;
        assert.deepEqual(Array.from(new Uint8Array(original.sent[0].wasm)), [1, 2, 3]);
        f.requests.push([3, first, job, 0, [0xCE, 0xB1]], [4, 0n, job, 250]);
        original.onmessage({data:{kind:'ready'}});
        assert.deepEqual(f.events.shift(), [1, first, []]);
        assert.equal(original.sent[1].id, job);
        assert.equal(new TextDecoder().decode(original.sent[1].tex), 'α');
        f.exports.memory.grow(1);
        original.onmessage({data:{kind:'answer', id:job, bytes:new Uint8Array([8, 9, 10]).buffer}});
        assert.deepEqual(f.events.shift(), [6, job, [8, 9, 10]]);
        f.requests.push([2, first, 0n, 0], [1, second, 0n, 0, [5]]);
        service.drain();
        assert.equal(original.dead, true);
        oldHandler({data:{kind:'answer', id:job, bytes:null}});
        assert.deepEqual(f.events, []);
        const worker = f.workers[1];
        worker.onmessage({data:{kind:'answer', id:second, bytes:new ArrayBuffer(1024 * 1024 + 1)}});
        assert.deepEqual(f.events.shift(), [6, second, []]);
        const lastHandler = worker.onmessage;
        service.dispose();
        lastHandler({data:{kind:'ready'}});
        assert.equal(worker.dead, true);
        assert.deepEqual(f.events, []);
    } finally {
        service.dispose();
    }
    assert.equal(f.disposals, 1);
});

test('spawn and post failures return their original tokens and timeout dispatch drains follow-up work', async () => {
    const f = fixture();
    const service = createRuneMathLoader(f.exports, () => { throw Error('worker unavailable'); });
    try {
        f.requests.push([1, 7n, 0n, 0], [3, 9n, 10n, 0, [65]], [4, 0n, 11n, 0]);
        service.drain();
        assert.deepEqual(f.events, [[2, 7n, []], [5, 10n, []]]);
        f.requests.push([3, 7n, 12n, 0]);
        await new Promise(resolve => setTimeout(resolve, 10));
        assert.deepEqual(f.events.slice(2), [[7, 11n, []], [5, 12n, []]]);
    } finally {
        service.dispose();
    }
});

const waitForReads = () => new Promise(resolve => setTimeout(resolve, 10));
const fetchRequest = (asset, token, delay = 1500) => [
    5, asset, token, delay,
    encoder.encode(asset === 1n ? 'σ/ratex-math.wasm.deflate' : 'σ/katex-fonts.pack.deflate')
];

test('the two bounded downloads can return in reverse order while the reactor grows memory', async () => {
    const f = fixture();
    const pending = new Map();
    const service = createRuneMathLoader(f.exports, f.makeWorker, (url, {signal}) => {
        assert.ok(!signal.aborted);
        return new Promise(resolve => pending.set(url, resolve));
    });
    try {
        f.requests.push(fetchRequest(1n, 9n), fetchRequest(2n, 10n));
        service.drain();
        assert.deepEqual([...pending.keys()], ['σ/ratex-math.wasm.deflate', 'σ/katex-fonts.pack.deflate']);
        pending.get('σ/katex-fonts.pack.deflate')(new Response(new Uint8Array([4, 5])));
        f.exports.memory.grow(1);
        await waitForReads();
        assert.deepEqual(f.events, [[9, 10n, [4, 5]]]);
        pending.get('σ/ratex-math.wasm.deflate')(new Response(new ReadableStream({
            start(controller) {
                for (const value of [1, 2, 3]) controller.enqueue(new Uint8Array([value]));
                controller.close();
            }
        }), {headers:{'Content-Length':'2'}}));
        await waitForReads();
        assert.deepEqual(f.events, [[9, 10n, [4, 5]], [8, 9n, [1, 2, 3]]]);
    } finally {
        service.dispose();
    }
});

test('the math loader aborts HTML, non-OK and oversized responses without consuming a large body', async () => {
    const f = fixture();
    let cancelCount = 0;
    const responses = [
        new Response('wrong destination', {status:404}),
        new Response('index', {headers:{'Content-Type':'Text/HTML; charset=UTF-8'}}),
        new Response('<html>', {headers:{'Content-Type':'application/XHTML+xml'}}),
        new Response(new ReadableStream({cancel() { cancelCount++; }}), {headers:{'Content-Length':'2097153'}}),
        new Response(new ReadableStream({
            start(controller) {
                controller.enqueue(new Uint8Array(2048 * 1024));
                controller.enqueue(new Uint8Array([1]));
            },
            cancel() { cancelCount++; }
        })),
        new Response(null),
        null
    ];
    const service = createRuneMathLoader(f.exports, f.makeWorker, () => {
        const res = responses.shift();
        if (!res) throw Error('network unavailable');
        return res;
    });
    try {
        for (let token = 1n; responses.length; token++) {
            f.requests.push(fetchRequest(1n, token));
            service.drain();
            await waitForReads();
            assert.deepEqual(f.events.shift(), [8, token, []]);
        }
        assert.equal(cancelCount, 2);
    } finally {
        service.dispose();
    }
});

test('switching URLs and disposal abort in-flight fetches, and timeout publishes only once', async () => {
    const f = fixture(), pending = [];
    const service = createRuneMathLoader(f.exports, f.makeWorker, (_, {signal}) =>
        new Promise(resolve => pending.push({signal,resolve})));
    try {
        f.requests.push(fetchRequest(1n, 2n), fetchRequest(2n, 3n), [6, 0n, 0n, 0],
            fetchRequest(1n, 4n, 0), fetchRequest(2n, 5n));
        service.drain();
        assert.deepEqual(pending.map(p => p.signal.aborted), [true, true, false, false]);
        await waitForReads();
        assert.equal(pending[2].signal.aborted, true);
        assert.deepEqual(f.events, [[8, 4n, []]]);
        service.dispose();
        assert.equal(pending[3].signal.aborted, true);
        for (const slot of pending) slot.resolve(new Response(new Uint8Array([40])));
        await waitForReads();
        assert.deepEqual(f.events, [[8, 4n, []]]);
    } finally {
        service.dispose();
    }
});
